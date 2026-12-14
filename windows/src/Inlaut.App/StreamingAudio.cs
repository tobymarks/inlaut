using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace Inlaut.App;

/// One continuous resampler per take. Keep only mono 16 kHz blocks and a
/// short input queue, even when the device supplies multichannel float audio.
internal sealed class StreamingAudio
{
    internal const int Rate = 16000;
    internal const int MaxSeconds = 30 * 60;
    private const int Block = 1024;
    private readonly BufferedWaveProvider _input;
    private readonly ISampleProvider _samples;
    private readonly int _readThreshold;
    private readonly int _limit;
    private readonly bool _retain;
    private readonly List<float[]> _blocks = [];
    private readonly float[] _scratch = new float[Block];
    private int _count;
    public bool Full => _count >= _limit;
    public float Level { get; private set; }

    public StreamingAudio(WaveFormat format, bool retain = true, int limit = Rate * MaxSeconds)
    {
        _retain = retain;
        _limit = limit;
        _input = new BufferedWaveProvider(format, TimeSpan.FromSeconds(1)) { ReadFully = false };
        ISampleProvider mono = new MonoProvider(_input.ToSampleProvider());
        _samples = format.SampleRate == Rate ? mono : new WdlResamplingSampleProvider(mono, Rate);
        // Keep enough input for the filter so a packet boundary never looks like EOF.
        _readThreshold = ((int)Math.Ceiling((double)Block * format.SampleRate / Rate) + 32) * format.BlockAlign;
    }

    public void Append(ReadOnlySpan<byte> bytes)
    {
        float peak = 0;
        bool updated = false;
        while (!bytes.IsEmpty && !Full)
        {
            int length = Math.Min(bytes.Length, _input.BufferLength - _input.BufferedBytes);
            _input.AddSamples(bytes[..length]);
            bytes = bytes[length..];
            while (_input.BufferedBytes >= _readThreshold && !Full)
            {
                if (!ReadBlock(ref peak)) throw new InvalidDataException("Audio conversion stalled.");
                updated = true;
            }
        }
        if (updated) Level = Math.Clamp(peak, 0, 1);
    }

    private bool ReadBlock(ref float peak)
    {
        int read = _samples.Read(_scratch);
        if (read == 0) return false;
        for (int i = 0; i < read; i++) peak = Math.Max(peak, Math.Abs(_scratch[i]));
        if (_retain)
        {
            int keep = Math.Min(read, _limit - _count);
            _blocks.Add(_scratch[..keep]);
            _count += keep;
        }
        return true;
    }

    public float[] Finish()
    {
        if (!_retain) return [];
        float peak = 0;
        while (!Full && ReadBlock(ref peak)) { }
        var result = new float[_count];
        int offset = 0;
        foreach (var block in _blocks)
        {
            block.CopyTo(result, offset);
            offset += block.Length;
        }
        _blocks.Clear();
        return result;
    }

    private sealed class MonoProvider(ISampleProvider source) : ISampleProvider
    {
        private float[] _input = [];
        public WaveFormat WaveFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(source.WaveFormat.SampleRate, 1);
        public int Read(Span<float> buffer)
        {
            int channels = source.WaveFormat.Channels;
            int length = buffer.Length * channels;
            if (_input.Length < length) _input = new float[length];
            int frames = source.Read(_input.AsSpan(0, length)) / channels;
            for (int i = 0; i < frames; i++)
            {
                float value = 0;
                for (int c = 0; c < channels; c++) value += _input[i * channels + c];
                buffer[i] = value / channels;
            }
            return frames;
        }
    }
}
