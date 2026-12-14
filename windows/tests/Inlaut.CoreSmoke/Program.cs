using Inlaut.Core;

var pipeline = new TextPipeline { VoiceCommandsEnabled = false, SharpSEnabled = false };
foreach (var text in new[] { "100000 Euro", "Warte...", "Jaaa!", "Grüße, Straße, Öl?", "Zeile eins\n\nZeile zwei" })
{
    if (pipeline.ProcessDictation(text) != text)
        throw new Exception("Text was corrupted by preprocessing");
}
Console.WriteLine("PASS: numbers, ellipses, repeated letters, Unicode and line breaks preserved");

var commands = new TextPipeline();
if (commands.ProcessDictation("Erste Zeile neue Zeile zweite Zeile neuer Absatz letzter Absatz") != "Erste Zeile\nZweite Zeile\n\nLetzter Absatz")
    throw new Exception("German line/paragraph commands differ.");
Console.WriteLine("PASS: German new-line and new-paragraph commands produce expected breaks");

foreach (int dpi in new[] { 96, 120, 144, 168, 192, 240, 288 })
{
    foreach (int textWidth in new[] { 90, 180, 360 })
    {
        var measured = new System.Drawing.Size((int)Math.Ceiling(textWidth * dpi / 96.0), (int)Math.Ceiling(22 * dpi / 96.0));
        var layout = Inlaut.App.IndicatorLayout.Create(dpi, measured);
        if (layout.Icon.Right >= layout.Text.Left || layout.Text.Right >= layout.Bars.Left ||
            layout.Bars.Right >= layout.Size.Width || layout.Text.Bottom >= layout.Size.Height || layout.Text.Size != measured)
            throw new Exception($"HUD overlap at {dpi} DPI");
    }
}
Console.WriteLine("PASS: nonoverlapping HUD geometry at 100–300% scaling and enlarged text");

string captureRoot = Path.Combine(Path.GetTempPath(), "inlaut-capture-test-" + Guid.NewGuid());
try
{
    // Every possible microphone PCM16 value must survive saving exactly.
    float[] samples = Enumerable.Range(short.MinValue, 65536).Select(n => n / 32768f).ToArray();
    var capture = new DictationCapture(captureRoot, samples, 16000, new { test = true });
    capture.Prepared(samples[100..200]);
    capture.Complete("Grüße 100000", "Grüße 100000", .00625, .01);
    using var reader = new BinaryReader(File.OpenRead(Path.Combine(capture.DirectoryPath, "recorded.wav")));
    if (new string(reader.ReadChars(4)) != "RIFF" || reader.ReadInt32() != 36 + samples.Length * 2)
        throw new Exception("Invalid WAV header");
    reader.BaseStream.Position = 20;
    if (reader.ReadInt16() != 1 || reader.ReadInt16() != 1 || reader.ReadInt32() != 16000)
        throw new Exception("Incorrect PCM format");
    reader.BaseStream.Position = 44;
    for (int i = short.MinValue; i <= short.MaxValue; i++)
        if (reader.ReadInt16() != i) throw new Exception("Microphone sample changed during capture");
    if (new FileInfo(Path.Combine(capture.DirectoryPath, "recognizer-input.wav")).Length != 244)
        throw new Exception("Wrong prepared audio length");
    using var result = System.Text.Json.JsonDocument.Parse(File.ReadAllText(Path.Combine(capture.DirectoryPath, "result.json")));
    if (result.RootElement.GetProperty("rawText").GetString() != "Grüße 100000") throw new Exception("Transcript mismatch");
    var second = new DictationCapture(captureRoot, [], 16000, new { test = true });
    second.Prepared([]);
    second.Complete("", "", 0, 0);
    if (capture.DirectoryPath == second.DirectoryPath) throw new Exception("Capture overwritten");
    Console.WriteLine("PASS: lossless PCM16 capture, prepared audio, Unicode transcript and empty result");
}
finally { Directory.Delete(captureRoot, true); }

var english = new TextPipeline { Languages = [SpokenLanguage.English] };
if (english.ProcessDictation("First line new line second line new paragraph last paragraph") != "First line\nSecond line\n\nLast paragraph" || english.ProcessDictation("gross") != "gross" || english.ProcessDictation("neue Zeile") != "neue Zeile")
    throw new Exception("English pipeline commands or language isolation failed");
Console.WriteLine("PASS: English commands and isolation from German spelling/commands");

foreach (var (input, expected) in new[]
{
    ("draussen.", "draußen."),
    ("(Füsse), »draussen«!", "(Füße), »draußen«!"),
    ("draussen\tfüsse\r\naussen", "draußen\tfüße\r\naußen"),
    ("  draussen  füsse\n", "  draußen  füße\n"),
    ("aussenden Fussel Grossist blossom weissagen", "aussenden Fussel Grossist blossom weissagen"),
    ("🦶 Füsse — draussen…", "🦶 Füße — draußen…")
})
{
    string actual = SharpS.Apply(input);
    if (actual != expected) throw new Exception($"German spelling changed word boundaries: {input} => {actual}");
}
Console.WriteLine("PASS: German spelling at punctuation/Unicode/whitespace boundaries; exceptions preserved");

// A WAV whose header claims more data than the file holds must not be trusted
// with the allocation: the sample count is capped to the bytes actually there.
string waveRoot = Path.Combine(Path.GetTempPath(), "inlaut-wavereader-test-" + Guid.NewGuid());
Directory.CreateDirectory(waveRoot);
try
{
    string lying = Path.Combine(waveRoot, "lying.wav");
    using (var writer = new BinaryWriter(File.Open(lying, FileMode.Create)))
    {
        writer.Write("RIFF".ToCharArray()); writer.Write(36 + 20); writer.Write("WAVE".ToCharArray());
        writer.Write("fmt ".ToCharArray()); writer.Write(16);
        writer.Write((short)1); writer.Write((short)1); writer.Write(16000);
        writer.Write(32000); writer.Write((short)2); writer.Write((short)16);
        writer.Write("data".ToCharArray()); writer.Write(int.MaxValue - 8);  // claims ~2 GB, delivers 20 bytes
        for (int i = 0; i < 10; i++) writer.Write((short)(i * 1000));
    }
    var wave = new Inlaut.Platform.Windows.WaveReader(lying);
    if (wave.SampleRate != 16000 || wave.Samples.Length != 10)
        throw new Exception($"Lying WAV data size was not capped: {wave.Samples.Length} samples");
    if (Math.Abs(wave.Samples[1] - 1000 / 32768f) > 1e-6) throw new Exception("Capped samples were converted wrongly");
    Console.WriteLine("PASS: WAV sample allocation capped to the bytes present in the file");
}
finally { Directory.Delete(waveRoot, true); }

CorpusChecks.Run();

foreach (int rate in new[] { 8000, 16000, 44100, 48000, 96000 })
{
    var format = NAudio.Wave.WaveFormat.CreateIeeeFloatWaveFormat(rate, 2);
    var input = new float[rate * 2 * 3];
    for (int i = 0; i < input.Length / 2; i++)
        input[2 * i] = input[2 * i + 1] = .2f * (float)Math.Sin(2 * Math.PI * 440 * i / rate);
    var bytes = System.Runtime.InteropServices.MemoryMarshal.AsBytes(input.AsSpan());
    var continuous = new Inlaut.App.StreamingAudio(format);
    continuous.Append(bytes);
    var expected = continuous.Finish();
    var packets = new Inlaut.App.StreamingAudio(format);
    var capped = new Inlaut.App.StreamingAudio(format, limit: 12345);
    var preview = new Inlaut.App.StreamingAudio(format, retain: false);
    while (!bytes.IsEmpty)
    {
        int length = Math.Min(317 * format.BlockAlign, bytes.Length);
        packets.Append(bytes[..length]);
        capped.Append(bytes[..length]);
        preview.Append(bytes[..length]);
        bytes = bytes[length..];
    }
    var result = packets.Finish();
    if (Math.Abs(result.Length - 48000) > 10 || !result.SequenceEqual(expected) ||
        result.Max(Math.Abs) is < .15f or > .25f || !capped.Full ||
        !capped.Finish().SequenceEqual(result.Take(12345)) || preview.Level <= 0 || preview.Finish().Length != 0)
        throw new Exception($"Streaming conversion failed at {rate} Hz ({result.Length} samples)");
}
Console.WriteLine("PASS: packet boundaries, sample rates, recording limit and preview retention");
