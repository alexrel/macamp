import Foundation

// Presets: the ones this plug-in brings, and Winamp's `.sps` files from the presets folder.

/// A program and its four sliders: code run on start and on a new format, for every sample, and when a slider moves
struct Preset: Equatable {
    /// Where the preset came from: a built-in's name, or `file:` and the file's name; saved as the current preset
    var id: String
    var name: String
    /// Init, Per sample, Slider change, as in Winamp's editor
    var code: [String]
    /// 0...1000 each; the script reads them as `slider1`...`slider4` in 0...1
    var sliders: [Int]
    /// Per slider: its name under it, the label at the top, the label at the bottom
    var labels: [[String]]

    static let sectionNames = ["init", "per sample", "slider change"]
    static let sliderCount = 4
    static let labelCount = 3

    init(name: String, sliders: [Int], labels: [[String]], initCode: String = "", sample: String, slider: String = "") {
        id = name
        self.name = name
        code = [initCode, sample, slider]
        self.sliders = sliders + Array(repeating: 0, count: Self.sliderCount - sliders.count)
        self.labels = labels + Array(repeating: ["", "", ""], count: Self.sliderCount - labels.count)
    }

    /// The sliders the window shows: those with a label or that the code reads (Winamp's "mix to mono" has neither)
    var used: [Bool] {
        zip(labels, reads("slider")).map { labels, read in read || labels.contains { !$0.isEmpty } }
    }

    /// The trigger keys the window lets press: those the code reads
    var triggers: [Bool] { reads("trig") }

    /// `name1`...`name4` in the code, any case, as EEL2 has names
    private func reads(_ name: String) -> [Bool] {
        (1...Self.sliderCount).map { n in
            code.contains { $0.range(of: "\\b\(name)\(n)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
        }
    }
}

// MARK: - The window's layout

extension Preset {
    /// The slider columns' places, as skin/build_skin_in_figcraft.py draws them (1x points)
    enum Layout {
        static let firstColumnX = 6
        static let columnWidth = 51
        static let sliderX = 20
        static let sliderY = 48
        static let textX = 1
        /// Each label text control's id prefix and y
        static let texts = [("top", 40), ("bottom", 89), ("name", 98)]
    }

    /// One `skin_set`: the used sliders and their labels side by side in the middle of the well, the rest hidden
    static func layout(used: [Bool]) -> [[String: Any]] {
        let count = used.filter { $0 }.count
        var x = Layout.firstColumnX + (sliderCount - count) * Layout.columnWidth / 2
        var controls: [[String: Any]] = []
        for (slider, shown) in used.enumerated() {
            controls.append(["setting": "slider\(slider + 1)", "visible": shown, "at": [x + Layout.sliderX, Layout.sliderY]])
            for (kind, y) in Layout.texts { controls.append(["id": "\(kind)\(slider + 1)", "visible": shown, "at": [x + Layout.textX, y]]) }
            if shown { x += Layout.columnWidth }
        }
        return controls
    }
}

// MARK: - Winamp's .sps files

extension Preset {
    static let fileIDPrefix = "file:"
    static let fileExtension = "sps"
    /// The file's one section
    static let section = "[sps preset]"
    /// As Winamp's MAX_CODE_LEN
    static let maxCodeLength = 32_768
    /// Winamp's MAX_LABEL_LEN less its terminator
    static let maxLabelLength = 31
    /// Three sections of code as hex and the labels fit well inside this
    static let maxFileBytes = 512 * 1024

    /// An INI section `[SPS PRESET]`: `slider1`...`slider4`, `labels_<slider>_<0 name, 1 top, 2 bottom>`, and each code
    /// as `code<n>_size` and `code<n>_data`, its bytes in hex (Windows adds a checksum byte after them). A file from
    /// anywhere: sizes are capped, the code only ever runs in the script's own memory.
    init?(sps data: Data, fileName: String) {
        guard data.count <= Self.maxFileBytes,
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else { return nil }
        var values: [String: String] = [:]
        var inSection = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = line.lowercased() == Self.section
            } else if inSection, let equals = line.firstIndex(of: "=") {
                values[line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()] = String(line[line.index(after: equals)...])
            }
        }
        guard !values.isEmpty else { return nil }
        func number(_ key: String) -> Int { Int(values[key]?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0 }
        id = Self.fileIDPrefix + fileName
        name = (fileName as NSString).deletingPathExtension
        sliders = (1...Self.sliderCount).map { min(Constants.sliderMax, max(0, number("slider\($0)"))) }
        labels = (0..<Self.sliderCount).map { slider in
            (0..<Self.labelCount).map { String((values["labels_\(slider)_\($0)"] ?? "").prefix(Self.maxLabelLength)) }
        }
        code = (0..<Self.sectionNames.count).map { Self.code(hex: values["code\($0)_data"] ?? "", size: number("code\($0)_size")) }
    }

    /// Up to `size` bytes of the hex, stopping at the first zero byte, as Winamp read it
    static func code(hex: String, size: Int) -> String {
        let limit = min(max(0, size), maxCodeLength)
        var bytes: [UInt8] = []
        var high: UInt8?
        for character in hex.utf8 {
            guard bytes.count < limit, let nibble = UInt8(String(UnicodeScalar(character)), radix: 16) else { break }
            guard let first = high else { high = nibble; continue }
            let byte = first << 4 | nibble
            if byte == 0 { break }
            bytes.append(byte)
            high = nil
        }
        // Comments may hold Windows-1252 letters; the code itself is ASCII
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .windowsCP1252) ?? ""
    }

    /// Every `.sps` in the folder, by name as Finder sorts them; unreadable ones are left out
    static func files(in folder: URL) -> [Preset] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == fileExtension }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFileBytes,
                      let data = try? Data(contentsOf: url) else { return nil }
                return Preset(sps: data, fileName: url.lastPathComponent)
            }
    }
}

// MARK: - Built-in presets

extension Preset {
    /// Our own programs, in the language Winamp's SPS presets were written in. The first passes the sound unchanged
    /// until a slider moves, so turning the plug-in on changes nothing by itself.
    static let builtIn: [Preset] = [
        Preset(name: "Stereo Width", sliders: [500, 0],
               labels: [["Width", "Wide", "Mono"], ["Mono bass", "300 Hz", "Off"]],
               sample: """
               // the side's lows taken out first, so the bass stays in the middle however wide the rest
               m = (spl0 + spl1) * 0.5; s = (spl0 - spl1) * 0.5; low = s + (low - s) * k;
               s = (s - low) * width; spl0 = m + s; spl1 = m - s;
               """,
               slider: "width = slider1 * 2; k = exp(-2 * $pi * slider2 * 300 / srate);"),
        Preset(name: "Vocal Remover", sliders: [1000, 500],
               labels: [["Remove", "All", "Off"], ["Keep bass", "400 Hz", "50 Hz"]],
               sample: """
               // what both channels share, less its lows: the voice in the middle of most mixes
               m = (spl0 + spl1) * 0.5; low = m + (low - m) * k;
               c = amount * (m - low); spl0 -= c; spl1 -= c;
               """,
               slider: "amount = slider1; k = exp(-2 * $pi * (50 + slider2 * 350) / srate);"),
        Preset(name: "Echo", sliders: [300, 400, 400, 0],
               labels: [["Delay", "1 s", "20 ms"], ["Repeats", "Many", "One"], ["Level", "Loud", "Off"], ["Ping-pong", "Wide", "Off"]],
               initCode: "buf = 0; pos = 0; frozen = 0;",
               sample: """
               // Trigger 1 freezes the repeats (nothing new goes in, nothing fades) and lets them go; Trigger 2 clears them
               trig1 ? (trig1 = 0; frozen = 1 - frozen);
               trig2 ? (trig2 = 0; frozen = 0; memset(buf, 0, srate * 2));
               // Ping-pong: the sound goes in on the left and each repeat crosses to the other side
               i = pos * 2; d0 = buf[i]; d1 = buf[i + 1]; fb = frozen ? 1 : feedback; open = 1 - frozen;
               m = (spl0 + spl1) * 0.5; in0 = (spl0 + (m - spl0) * pingpong) * open; in1 = spl1 * (1 - pingpong) * open;
               buf[i] = in0 + (d0 + (d1 - d0) * pingpong) * fb; buf[i + 1] = in1 + (d1 + (d0 - d1) * pingpong) * fb;
               spl0 += d0 * level; spl1 += d1 * level;
               pos += 1; pos >= length ? (pos = 0);
               """,
               slider: """
               length = max(1, floor(srate * (0.02 + slider1 * 0.98))); feedback = slider2 * 0.85; level = slider3;
               pingpong = slider4;
               """),
        Preset(name: "Tremolo & Auto-Pan", sliders: [300, 600, 0, 0],
               labels: [["Speed", "12 Hz", "0.2 Hz"], ["Depth", "Deep", "Off"], ["Mode", "Pan", "Tremolo"], ["Shape", "Square", "Smooth"]],
               initCode: "phase = 0;",
               sample: """
               // Trigger 1 starts the wave again at full volume, on the beat; Shape bends the sine towards on / off
               trig1 ? (trig1 = 0; phase = 1.5 * $pi);
               phase += step; phase > 2 * $pi ? (phase -= 2 * $pi);
               l = atan(sin(phase) * hard) / atan(hard) * 0.5 + 0.5; t = 1 - depth * (1 - pan) * l;
               spl0 *= t * (1 - depth * pan * l); spl1 *= t * (1 - depth * pan * (1 - l));
               """,
               slider: "step = 2 * $pi * (0.2 + slider1 * 11.8) / srate; depth = slider2; pan = slider3; hard = 0.01 + slider4 * 30;"),
        Preset(name: "Overdrive", sliders: [400, 600, 700, 1000],
               labels: [["Drive", "Hot", "Clean"], ["Tone", "Bright", "Dark"], ["Level", "Loud", "Quiet"], ["Mix", "Wet", "Dry"]],
               sample: """
               a0 = atan(spl0 * gain) * norm; a1 = atan(spl1 * gain) * norm;
               t0 = a0 + (t0 - a0) * k; t1 = a1 + (t1 - a1) * k;
               spl0 += (t0 * level - spl0) * mix; spl1 += (t1 * level - spl1) * mix;
               """,
               slider: """
               gain = 1 + slider1 * 29; norm = 1 / atan(gain);
               k = exp(-2 * $pi * (1500 + slider2 * 13500) / srate); level = slider3 * 1.2; mix = slider4;
               """),
        Preset(name: "Lo-Fi", sliders: [500, 300, 1000],
               labels: [["Bits", "2 bit", "16 bit"], ["Rate", "Low", "Full"], ["Mix", "Wet", "Dry"]],
               sample: """
               n += 1; n >= hold ? (n = 0; h0 = floor(spl0 * steps + 0.5) / steps; h1 = floor(spl1 * steps + 0.5) / steps);
               spl0 += (h0 - spl0) * mix; spl1 += (h1 - spl1) * mix;
               """,
               slider: "steps = pow(2, 15 - floor(slider1 * 14)); hold = 1 + floor(slider2 * 31); mix = slider3;"),
        Preset(name: "Stutter", sliders: [300, 1000],
               labels: [["Length", "1 s", "30 ms"], ["Mix", "Loop", "Dry"]],
               initCode: "buf = 0; size = srate * 2; at = 0; looping = 0;",
               sample: """
               // Trigger 1: the last moment again and again; 2: back to the music; 3: the loop half as long; 4: backwards
               trig1 ? (trig1 = 0; looping = 1; read = 0; cycle = length; reverse = 0; start = at - length; start < 0 ? (start += size));
               trig2 ? (trig2 = 0; looping = 0);
               trig3 ? (trig3 = 0; cycle = max(64, floor(cycle / 2)); read >= cycle ? (read = 0));
               trig4 ? (trig4 = 0; reverse = 1 - reverse);
               looping ? (
                 i = start + (reverse ? cycle - 1 - read : read); i >= size ? (i -= size);
                 spl0 += (buf[i * 2] - spl0) * mix; spl1 += (buf[i * 2 + 1] - spl1) * mix;
                 read += 1; read >= cycle ? (read = 0)
               ) : (
                 buf[at * 2] = spl0; buf[at * 2 + 1] = spl1;
                 at += 1; at >= size ? (at = 0)
               );
               """,
               slider: "length = max(64, floor(srate * (0.03 + slider1 * 0.97))); mix = slider2;"),
    ]
}
