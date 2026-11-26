import Foundation

extension AudioMetadataService {
    // MARK: - ID3v1 Parser
    
    func readID3v1(from url: URL, into tag: inout ID3v1Tag) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        
        let fileSize = (try? file.seekToEnd()) ?? 0
        guard fileSize >= 128 else { return }
        
        try? file.seek(toOffset: fileSize - 128)
        guard let data = try? file.read(upToCount: 128), data.count == 128 else { return }
        
        // Header must be "TAG"
        guard data[0] == 0x54, data[1] == 0x41, data[2] == 0x47 else { return }
        
        tag.hasTag = true
        tag.title = decodeID3String(data[3..<33])
        tag.artist = decodeID3String(data[33..<63])
        tag.album = decodeID3String(data[63..<93])
        tag.year = decodeID3String(data[93..<97])
        
        // Check for ID3v1.1 track number at offset 125/126
        if data[125] == 0x00 && data[126] != 0x00 {
            tag.comment = decodeID3String(data[97..<125])
            tag.trackNumber = data[126]
        } else {
            tag.comment = decodeID3String(data[97..<127])
            tag.trackNumber = 0
        }
        
        tag.genreIndex = data[127]
    }
    
    private func decodeID3String(_ slice: Data) -> String {
        let bytes = Data(slice)
        // Strip trailing nulls and spaces
        var end = bytes.count
        while end > 0 && (bytes[end - 1] == 0 || bytes[end - 1] == 32) {
            end -= 1
        }
        guard end > 0 else { return "" }
        let sub = bytes[0..<end]
        
        // UTF-8, else CP1251 when the bytes look Cyrillic, else Latin-1 (keeps "Björk" intact)
        return TextEncoding.decode(Data(sub))
    }

    // MARK: - ID3v1 Tag Generator
    
    func buildID3v1Tag(_ tag: ID3v1Tag) -> Data {
        var data = Data(count: 128)
        data[0] = 0x54 // 'T'
        data[1] = 0x41 // 'A'
        data[2] = 0x47 // 'G'
        
        encodeString(tag.title, into: &data, offset: 3, length: 30)
        encodeString(tag.artist, into: &data, offset: 33, length: 30)
        encodeString(tag.album, into: &data, offset: 63, length: 30)
        encodeString(tag.year, into: &data, offset: 93, length: 4)
        encodeString(tag.comment, into: &data, offset: 97, length: 28)
        
        data[125] = 0x00 // ID3v1.1 indicator
        data[126] = tag.trackNumber
        data[127] = tag.genreIndex
        
        return data
    }
    
    private func encodeString(_ string: String, into data: inout Data, offset: Int, length: Int) {
        // Encode using Windows-1251 (or ISO Latin 1 fallback) so Russian titles display authentically
        let cfEnc = CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue)
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
        let bytes = string.data(using: String.Encoding(rawValue: nsEnc)) ?? string.data(using: .isoLatin1) ?? string.data(using: .utf8) ?? Data()
        
        let writeCount = min(bytes.count, length)
        for i in 0..<writeCount {
            data[offset + i] = bytes[i]
        }
    }
}
