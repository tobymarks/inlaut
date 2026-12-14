using System.Diagnostics;
using System.Runtime.InteropServices;
using Inlaut.Platform.Windows;

namespace Inlaut.App;

public class KeyTrigger : IDisposable
{
    public Action? OnStart { get; set; }
    public Action? OnStop { get; set; }
    public Action? OnCancel { get; set; }
    public string Mode { get; set; } = "combined";

    private uint _triggerVkCode;
    private Action<uint>? _captureCallback;

    private enum Phase { Idle, Pressed, Holding, HandsFree }
    private Phase _phase = Phase.Idle;
    private DateTime _lastTapAt = DateTime.MinValue;
    private readonly TimeSpan _doubleTapWindow = TimeSpan.FromMilliseconds(400);
    private readonly int _holdDelayMs = 220;

    private System.Windows.Forms.Timer? _holdTimer;
    private bool _isSuspended;
    private long _startGeneration;
    public bool IsSuspended
    {
        get => _isSuspended;
        set { _isSuspended = value; ResetTake(); }
    }

    internal void ResetTake()
    {
        _startGeneration++;
        _phase = Phase.Idle;
        _keyDown = false;
        _lastTapAt = DateTime.MinValue;
        _ignoreNextRelease = false;
        _holdTimer?.Stop();
    }
    private bool _ignoreNextRelease = false;
    private bool _keyDown;

    private IntPtr _hookId = IntPtr.Zero;
    private NativeMethods.LowLevelKeyboardProc? _proc;
    private readonly Control _dispatcher;

    public KeyTrigger(Control dispatcher, uint initialTriggerVkCode = 0xA2) // Default: VK_LCONTROL
    {
        _triggerVkCode = initialTriggerVkCode;
        _dispatcher = dispatcher;
        _ = dispatcher.Handle;
        _holdTimer = new System.Windows.Forms.Timer { Interval = _holdDelayMs };
        _holdTimer.Tick += (_, _) => OnHoldTimerFired();
    }

    public void UpdateTriggerKey(uint newVkCode)
    {
        _startGeneration++;
        _triggerVkCode = newVkCode;
        _keyDown = false;
        _phase = Phase.Idle;
        _holdTimer?.Stop();
    }

    public void SetCaptureMode(Action<uint> callback)
    {
        _captureCallback = callback;
    }

    public void EndCaptureMode()
    {
        _captureCallback = null;
    }

    public void Start()
    {
        if (_hookId != IntPtr.Zero) return;

        _proc = HookCallback;
        using var curProcess = Process.GetCurrentProcess();
        using var curModule = curProcess.MainModule;
        IntPtr moduleHandle = NativeMethods.GetModuleHandle(curModule?.ModuleName);
        _hookId = NativeMethods.SetWindowsHookEx(NativeMethods.WH_KEYBOARD_LL, _proc, moduleHandle, 0);
    }

    public void Stop()
    {
        _startGeneration++;
        if (_hookId != IntPtr.Zero)
        {
            NativeMethods.UnhookWindowsHookEx(_hookId);
            _hookId = IntPtr.Zero;
        }

        _holdTimer?.Stop();
        _phase = Phase.Idle;
    }

    private bool MatchesTrigger(uint vkCode, uint flags)
    {
        // 1. Direct match with configured vkCode
        if (vkCode == _triggerVkCode) return true;

        // 2. Specific modifier subtleties
        if (_triggerVkCode == (uint)NativeMethods.VK_RCONTROL)
        {
            if (vkCode == (uint)NativeMethods.VK_CONTROL && (flags & 0x01) != 0) return true;
        }
        else if (_triggerVkCode == (uint)NativeMethods.VK_LCONTROL)
        {
            if (vkCode == (uint)NativeMethods.VK_CONTROL && (flags & 0x01) == 0) return true;
        }
        else if (_triggerVkCode == (uint)NativeMethods.VK_RMENU)
        {
            if (vkCode == (uint)NativeMethods.VK_MENU && (flags & 0x01) != 0) return true;
        }
        else if (_triggerVkCode == (uint)NativeMethods.VK_LMENU)
        {
            if (vkCode == (uint)NativeMethods.VK_MENU && (flags & 0x01) == 0) return true;
        }

        return false;
    }

    private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            var hookStruct = Marshal.PtrToStructure<NativeMethods.KBDLLHOOKSTRUCT>(lParam);
            // Our paste shortcut and other synthetic input must never trigger dictation.
            if ((hookStruct.flags & 0x10) != 0)
                return NativeMethods.CallNextHookEx(_hookId, nCode, wParam, lParam);
            int msg = wParam.ToInt32();

            // Key capture mode (for settings window)
            if (_captureCallback != null && (msg == NativeMethods.WM_KEYDOWN || msg == NativeMethods.WM_SYSKEYDOWN))
            {
                uint capturedVk = hookStruct.vkCode;
                // Refine generic modifier vkCodes to Left/Right
                if (capturedVk == (uint)NativeMethods.VK_CONTROL)
                {
                    capturedVk = (hookStruct.flags & 0x01) != 0 ? (uint)NativeMethods.VK_RCONTROL : (uint)NativeMethods.VK_LCONTROL;
                }
                else if (capturedVk == (uint)NativeMethods.VK_MENU)
                {
                    capturedVk = (hookStruct.flags & 0x01) != 0 ? (uint)NativeMethods.VK_RMENU : (uint)NativeMethods.VK_LMENU;
                }

                var callback = _captureCallback;
                _captureCallback = null;
                Post(() => callback(capturedVk));
                return (IntPtr)1; // Consume key during capture
            }

            if (IsSuspended)
                return NativeMethods.CallNextHookEx(_hookId, nCode, wParam, lParam);

            if (MatchesTrigger(hookStruct.vkCode, hookStruct.flags))
            {
                if (msg == NativeMethods.WM_KEYDOWN || msg == NativeMethods.WM_SYSKEYDOWN)
                {
                    HandleKeyDown();
                }
                else if (msg == NativeMethods.WM_KEYUP || msg == NativeMethods.WM_SYSKEYUP)
                {
                    HandleKeyUp();
                }
            }
            else
            {
                // Another key was pressed while holding our trigger key!
                // For example, user pressed Ctrl+C or Ctrl+V -> abort dictation trigger so shortcut functions normally!
                if ((msg == NativeMethods.WM_KEYDOWN || msg == NativeMethods.WM_SYSKEYDOWN) &&
                    (_phase == Phase.Pressed || _phase == Phase.Holding))
                {
                    _holdTimer?.Stop();
                    if (_phase == Phase.Holding)
                    {
                        // A shortcut is not the end of a dictated utterance.
                        // Discard audio instead of transcribing into a selection
                        // that Ctrl+A (or another shortcut) is about to change.
                        TriggerCancel();
                    }
                    _phase = Phase.Idle;
                    _lastTapAt = DateTime.MinValue;
                }
            }
        }

        return NativeMethods.CallNextHookEx(_hookId, nCode, wParam, lParam);
    }

    private void HandleKeyDown()
    {
        if (_keyDown) return;
        _keyDown = true;
        // Ignore key repeat while holding
        if (_phase == Phase.Holding || _phase == Phase.Pressed)
        {
            return;
        }

        if (_phase == Phase.HandsFree)
        {
            // A single tap finishes hands-free dictation
            _phase = Phase.Idle;
            _ignoreNextRelease = true;
            _holdTimer?.Stop();
            TriggerStop();
            return;
        }

        if (Mode == "toggle")
        {
            _phase = Phase.HandsFree;
            _ignoreNextRelease = true;
            _lastTapAt = DateTime.MinValue;
            TriggerStart();
            return;
        }

        // Check for double-tap from idle
        if (Mode == "combined" && _phase == Phase.Idle && (DateTime.UtcNow - _lastTapAt) < _doubleTapWindow)
        {
            _phase = Phase.HandsFree;
            _ignoreNextRelease = true;
            _lastTapAt = DateTime.MinValue;
            _holdTimer?.Stop();
            TriggerStart();
            return;
        }

        // First tap / press
        _phase = Phase.Pressed;
        _holdTimer?.Start();
    }

    private void HandleKeyUp()
    {
        _keyDown = false;
        if (_ignoreNextRelease)
        {
            _ignoreNextRelease = false;
            return;
        }

        if (_phase == Phase.Holding)
        {
            // Let go after holding -> finish dictation
            _phase = Phase.Idle;
            _holdTimer?.Stop();
            TriggerStop();
            return;
        }

        if (_phase == Phase.Pressed)
        {
            // Released before holdDelay -> it was a single tap!
            _holdTimer?.Stop();
            _phase = Phase.Idle;
            _lastTapAt = DateTime.UtcNow; // Wait for potential second tap
            return;
        }
    }

    private void OnHoldTimerFired()
    {
        _holdTimer?.Stop();
        if (_phase == Phase.Pressed)
        {
            _phase = Phase.Holding;
            TriggerStart();
        }
    }

    // Never run recording, layout or settings IO inside the keyboard hook.
    private void Post(Action action)
    {
        if (!_dispatcher.IsDisposed && _dispatcher.IsHandleCreated)
            _dispatcher.BeginInvoke(action);
    }

    private void TriggerStart()
    {
        long generation = ++_startGeneration;
        Post(() => { if (!IsSuspended && generation == _startGeneration) OnStart?.Invoke(); });
    }
    private void TriggerStop() => Post(() => OnStop?.Invoke());
    private void TriggerCancel()
    {
        // The hold timer may have queued a start which the UI has not processed.
        // Invalidate it before returning from the hook, then discard any recording
        // which already started. All microphone work stays outside the hook.
        _startGeneration++;
        Post(() => OnCancel?.Invoke());
    }

    public void Dispose()
    {
        Stop();
        _holdTimer?.Dispose();
        _holdTimer = null;
    }
}
