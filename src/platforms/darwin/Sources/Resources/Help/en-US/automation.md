# Automation

## Input and output

A request takes several files and one folder. With no folder, the output is written beside the first input.

## Shortcuts and AppleScript

The Shortcuts editor offers Archive, Unarchive, Compress, and Decompress actions. Each action takes files and returns the files it produced. Actions require the running process.

The AppleScript dictionary is named `Transform`. Each command takes a list of files and a `to` folder, and returns a list of files.

```applescript
tell application "Transform"
  set made to archive {POSIX file "/Users/me/Photos"} to POSIX file "/Users/me/Desktop"
end tell
```

`to` MAY be omitted. A non-empty result MAY be trusted.

## Related surfaces

See <a href="operations.html">Operations</a>.
