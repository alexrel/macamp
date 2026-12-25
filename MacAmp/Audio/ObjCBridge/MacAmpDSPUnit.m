#import "MacAmpDSPUnit.h"
#import <stdatomic.h>
#import <sys/mman.h>
#import <fcntl.h>
#import <unistd.h>

enum { MacAmpDSPMaxChannels = 8 };

/// Everything the render block touches: plain memory, set while render resources are (de)allocated
typedef struct {
    uint8_t *base;
    size_t size;
    float *in;
    float *out;
    _Atomic uint64_t *written;
    _Atomic uint64_t *processed;
    uint32_t channels;
    uint32_t frames;
    uint32_t latency;
    uint64_t silentUntil;
    _Atomic int flushPending;
    uint64_t wet;
    uint64_t dry;
    AudioBufferList *input;
    void *inputData[MacAmpDSPMaxChannels];
    uint32_t maxFrames;
} MacAmpDSPState;

/// A NaN or an infinity (a damaged float file, a plug-in's slip) would stay in a filter's memory for good: silence instead
static inline float MacAmpDSPFinite(float v) { return isfinite(v) ? v : 0; }

/// One block: into `in`, and out of `out` (or `in`, unprocessed) `latency` frames back
static void MacAmpDSPProcess(MacAmpDSPState *s, AudioBufferList *abl, uint32_t n) {
    if (!s->base || abl->mNumberBuffers != s->channels) return;
    const uint32_t ch = s->channels;
    const uint64_t mask = s->frames - 1;
    uint64_t w = atomic_load_explicit(s->written, memory_order_relaxed);
    if (atomic_exchange_explicit(&s->flushPending, 0, memory_order_acq_rel)) s->silentUntil = w;
    for (uint32_t c = 0; c < ch; c++) {
        const float *src = abl->mBuffers[c].mData;
        for (uint32_t f = 0; f < n; f++) s->in[((w + f) & mask) * ch + c] = MacAmpDSPFinite(src[f]);
    }
    uint64_t p = atomic_load_explicit(s->processed, memory_order_acquire);
    int64_t start = (int64_t)w - (int64_t)s->latency;
    // Processed up to the end of this block, and not a counter from nowhere
    bool wet = p <= w + n && (int64_t)p >= start + (int64_t)n;
    const float *ring = wet ? s->out : s->in;
    for (uint32_t c = 0; c < ch; c++) {
        float *dst = abl->mBuffers[c].mData;
        for (uint32_t f = 0; f < n; f++) {
            int64_t k = start + f;
            dst[f] = (k < 0 || (uint64_t)k < s->silentUntil) ? 0 : MacAmpDSPFinite(ring[((uint64_t)k & mask) * ch + c]);
        }
    }
    if (wet) s->wet += n; else s->dry += n;
    atomic_store_explicit(s->written, w + n, memory_order_release);
}

@implementation MacAmpDSPUnit {
    AUAudioUnitBus *_inputBus;
    AUAudioUnitBus *_outputBus;
    AUAudioUnitBusArray *_inputBusArray;
    AUAudioUnitBusArray *_outputBusArray;
    AVAudioPCMBuffer *_inputBuffer;
    MacAmpDSPState _state;
    NSString *_ringPath;
    uint32_t _ringNumber;
}

+ (AudioComponentDescription)componentDescription {
    AudioComponentDescription d = {0};
    d.componentType = kAudioUnitType_Effect;
    d.componentSubType = 'mDSP';
    d.componentManufacturer = 'MAmp';
    return d;
}

+ (void)registerUnit {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [AUAudioUnit registerSubclass:self asComponentDescription:self.componentDescription name:@"MacAmp: DSP/Effect plug-in" version:1];
    });
}

- (instancetype)initWithComponentDescription:(AudioComponentDescription)description
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError **)outError {
    self = [super initWithComponentDescription:description options:options error:outError];
    if (!self) return nil;
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
    _inputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    if (!_inputBus || !_outputBus) return nil;
    _inputBus.maximumChannelCount = MacAmpDSPMaxChannels;
    _outputBus.maximumChannelCount = MacAmpDSPMaxChannels;
    _inputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:@[_inputBus]];
    _outputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput busses:@[_outputBus]];
    _ringFrames = 1 << 16;
    _latencySeconds = 0.1;
    self.maximumFramesToRender = 4096;
    return self;
}

- (AUAudioUnitBusArray *)inputBusses { return _inputBusArray; }
- (AUAudioUnitBusArray *)outputBusses { return _outputBusArray; }

- (BOOL)allocateRenderResourcesAndReturnError:(NSError **)outError {
    if (![super allocateRenderResourcesAndReturnError:outError]) return NO;
    AVAudioFormat *format = _inputBus.format;
    if (format.channelCount != _outputBus.format.channelCount || format.channelCount > MacAmpDSPMaxChannels
        || format.isInterleaved || format.commonFormat != AVAudioPCMFormatFloat32) {
        if (outError) *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:kAudioUnitErr_FormatNotSupported userInfo:nil];
        return NO;
    }
    _inputBuffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:self.maximumFramesToRender];
    _state.input = _inputBuffer.mutableAudioBufferList;
    for (UInt32 i = 0; i < _state.input->mNumberBuffers; i++) _state.inputData[i] = _state.input->mBuffers[i].mData;
    _state.maxFrames = self.maximumFramesToRender;
    [self openRing:format];
    return YES;
}

- (void)deallocateRenderResources {
    [self closeRing];
    _state.input = NULL;
    _inputBuffer = nil;
    [super deallocateRenderResources];
}

- (void)dealloc { [self closeRing]; }

- (void)openRing:(AVAudioFormat *)format {
    [self closeRing];
    if (!_ringFolder) return;
    uint32_t channels = format.channelCount;
    uint32_t frames = 1;
    while (frames < _ringFrames) frames <<= 1;
    uint32_t latency = (uint32_t)llround(format.sampleRate * _latencySeconds);
    // The ring holds the delay, a block, and room for the plug-in to be ahead
    if (latency + 2 * _state.maxFrames > frames) latency = frames > 2 * _state.maxFrames ? frames - 2 * _state.maxFrames : 0;
    size_t size = MacAmpDSPRingDataOffset + 2 * (size_t)frames * channels * sizeof(float);
    [[NSFileManager defaultManager] createDirectoryAtURL:_ringFolder withIntermediateDirectories:YES attributes:nil error:nil];
    _ringNumber++;
    NSString *path = [_ringFolder.path stringByAppendingPathComponent:[NSString stringWithFormat:@"audio-%u.ring", _ringNumber]];
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return;
    void *base = ftruncate(fd, (off_t)size) == 0 ? mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) : MAP_FAILED;
    close(fd);
    if (base == MAP_FAILED) { unlink(path.fileSystemRepresentation); return; }
    uint32_t *header = base;
    header[1] = MacAmpDSPRingVersion;
    header[2] = (uint32_t)llround(format.sampleRate);
    header[3] = channels;
    header[4] = frames;
    header[5] = latency;
    header[0] = MacAmpDSPRingMagic;
    _state.base = base;
    _state.size = size;
    _state.in = (float *)((uint8_t *)base + MacAmpDSPRingDataOffset);
    _state.out = _state.in + (size_t)frames * channels;
    _state.written = (_Atomic uint64_t *)((uint8_t *)base + MacAmpDSPRingWrittenOffset);
    _state.processed = (_Atomic uint64_t *)((uint8_t *)base + MacAmpDSPRingProcessedOffset);
    _state.channels = channels;
    _state.frames = frames;
    _state.latency = latency;
    _state.silentUntil = 0;
    _state.wet = 0;
    _state.dry = 0;
    atomic_store(&_state.flushPending, 0);
    _ringPath = path;
    if (_ringReady) _ringReady(path, format.sampleRate, channels, frames, latency);
}

/// The plug-in keeps its own mapping of an unlinked file until it lets go
- (void)closeRing {
    if (_state.base) munmap(_state.base, _state.size);
    _state.base = NULL;
    if (_ringPath) unlink(_ringPath.fileSystemRepresentation);
    _ringPath = nil;
}

- (void)flush { atomic_store(&_state.flushPending, 1); }
- (uint64_t)wetFrames { return _state.wet; }
- (uint64_t)dryFrames { return _state.dry; }

- (AUInternalRenderBlock)internalRenderBlock {
    MacAmpDSPState *s = &_state;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags, const AudioTimeStamp *timestamp,
                              AUAudioFrameCount frames, NSInteger outputBus, AudioBufferList *output,
                              const AURenderEvent *events, AURenderPullInputBlock pullInput) {
        AudioBufferList *input = s->input;
        if (!input || !pullInput) return kAudioUnitErr_NoConnection;
        if (frames > s->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
        for (UInt32 i = 0; i < input->mNumberBuffers; i++) {
            input->mBuffers[i].mData = s->inputData[i];
            input->mBuffers[i].mDataByteSize = frames * sizeof(float);
        }
        AudioUnitRenderActionFlags pullFlags = 0;
        AUAudioUnitStatus status = pullInput(&pullFlags, timestamp, frames, 0, input);
        if (status != noErr) return status;
        UInt32 count = MIN(input->mNumberBuffers, output->mNumberBuffers);
        for (UInt32 i = 0; i < count; i++) {
            if (output->mBuffers[i].mData == NULL) output->mBuffers[i].mData = input->mBuffers[i].mData;
            else if (output->mBuffers[i].mData != input->mBuffers[i].mData)
                memcpy(output->mBuffers[i].mData, input->mBuffers[i].mData, frames * sizeof(float));
            output->mBuffers[i].mDataByteSize = frames * sizeof(float);
        }
        MacAmpDSPProcess(s, output, frames);
        return noErr;
    };
}

@end
