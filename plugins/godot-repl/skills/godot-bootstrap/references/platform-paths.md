# Platform-Specific Godot Binary Paths

Godot doesn't have one canonical install location. Use this list top-to-bottom; stop at the first hit and store as `$GODOT`.

## Windows

```
%LOCALAPPDATA%\Godot\Godot_v4.*_win64.exe
%LOCALAPPDATA%\Godot\Godot_v4.*_win64_console.exe     ← prefer for headless
C:\Program Files\Godot\godot.exe
C:\Program Files (x86)\Godot\godot.exe
%USERPROFILE%\scoop\apps\godot\current\godot.exe
%USERPROFILE%\AppData\Roaming\itch\apps\godot\godot.exe
```

> **`_console.exe` vs plain `.exe`:** The plain `.exe` is a Windows GUI subsystem binary — it silently detaches stdout, so `--headless --script` produces no captured output. Symptoms: script runs, exit code is right, but `print()` lines are missing. Use `_console.exe` for any non-interactive invocation; the plain `.exe` is fine for interactive `-e` editor sessions.

## macOS

```
/Applications/Godot.app/Contents/MacOS/Godot
~/Applications/Godot.app/Contents/MacOS/Godot
/opt/homebrew/bin/godot         # if installed via brew cask
```

## Linux

```
/usr/bin/godot
/usr/local/bin/godot
~/.local/bin/godot
~/bin/godot
flatpak run org.godotengine.Godot         # treat the whole string as a binary
```

## Version validation

After picking the path, always verify:

```bash
"$GODOT" --headless --version
```

| Output | Action |
|---|---|
| Starts with `4.` (e.g. `4.3.stable`, `4.6.beta`) | OK — use this binary |
| Starts with `3.` | Reject — godot-repl needs Godot 4.x |
| Empty / hangs | Wrong path or corrupted binary |
| Cross-arch warning (Wow64 etc.) | Architecture mismatch — find a native build |

## Distribution variants

| Variant | godot-repl works? |
|---|---|
| Standard (GDScript only) | ✓ |
| .NET / Mono (C# support) | ✓ — godot-repl is GDScript-side |
| Server (`_server.x86_64`) | ✓ — good for CI |
| Web build / export template | ✗ — not editors |

If the user has only an export template, that's not an editor binary and `-e` will refuse to launch. Ask them to download the editor build from godotengine.org.
