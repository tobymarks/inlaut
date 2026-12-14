using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace Inlaut.App;

public record MicrophoneOption(string Id, string Name)
{
    public override string ToString() => Name;
}

public class AudioRecorder : IDisposable
{
    private WasapiCapture? _capture;
    private MMDevice? _device;
    private StreamingAudio? _audio;
    private readonly object _gate = new();
    public bool IsRecording { get; private set; }
    public float CurrentLevel { get; private set; }
    public Exception? Failure { get; private set; }
    public string ActiveDeviceName { get; private set; } = "";
    public event Action? DeviceFailed;

    public static List<MicrophoneOption> Devices()
    {
        using var enumerator = new MMDeviceEnumerator();
        var result = new List<MicrophoneOption> { new("", UiText.Get("Windows-Standardmikrofon")) };
        foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active))
            using (device) result.Add(new(device.ID, device.FriendlyName));
        return result;
    }

    public void Start(string deviceId = "", bool retainAudio = true)
    {
        if (IsRecording) return;
        Dispose();
        Failure = null;
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            _device = string.IsNullOrEmpty(deviceId)
                ? enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console)
                : enumerator.GetDevice(deviceId);
            if (_device.State != DeviceState.Active) throw new InvalidOperationException(UiText.Get("Das gewählte Mikrofon ist nicht verbunden. Bitte in den Einstellungen ein anderes wählen."));
            ActiveDeviceName = _device.FriendlyName;
            _capture = new WasapiCapture(_device);
            var audio = new StreamingAudio(_capture.WaveFormat, retainAudio);
            _audio = audio;
            _capture.DataAvailable += (_, e) =>
            {
                lock (_gate)
                {
                    if (!IsRecording || audio != _audio || audio.Full || Failure != null) return;
                    try
                    {
                        audio.Append(e.Buffer.AsSpan(0, e.BytesRecorded));
                        CurrentLevel = audio.Level;
                    }
                    catch (Exception error) { Failure = error; }
                }
                if (Failure != null) DeviceFailed?.Invoke();
            };
            _capture.RecordingStopped += (_, e) =>
            {
                if (e.Exception == null) return;
                Failure = e.Exception;
                DeviceFailed?.Invoke();
            };
            IsRecording = true;
            _capture.StartRecording();
        }
        catch { Dispose(); throw; }
    }

    public float[] Stop() => StopCapture()?.Finish() ?? [];

    internal StreamingAudio? StopCapture()
    {
        if (_capture == null) return null;
        // Stop outside the buffer lock: capture shutdown joins its worker.
        try { _capture.StopRecording(); } catch (Exception error) { Failure ??= error; }
        try { _capture.Dispose(); } catch (Exception error) { Failure ??= error; }
        _capture = null;
        StreamingAudio? audio;
        lock (_gate)
        {
            IsRecording = false;
            CurrentLevel = 0;
            audio = _audio;
            _audio = null;
        }
        _device?.Dispose(); _device = null;
        if (Failure != null) throw new InvalidOperationException(UiText.Get("Die Mikrofonaufnahme wurde unterbrochen. Bitte das Gerät prüfen und erneut diktieren."), Failure);
        return audio;
    }

    internal static float[] ConvertTo16kMono(byte[] bytes, WaveFormat format)
    {
        var audio = new StreamingAudio(format);
        audio.Append(bytes);
        return audio.Finish();
    }

    public void Dispose()
    {
        IsRecording = false;
        try { _capture?.StopRecording(); } catch { }
        try { _capture?.Dispose(); } catch { }
        _capture = null;
        lock (_gate) { _audio = null; }
        _device?.Dispose(); _device = null;
        CurrentLevel = 0;
    }
}
