# 自动化

## 输入与输出

一次请求输入若干文件，并输入一个文件夹。没有输入文件夹时，输出写入第一个输入旁边。

## 快捷指令与 AppleScript

快捷指令编辑器提供“归档”、“解档”、“压缩”、“解压”动作。每个动作接收文件并返回生成的文件。动作需要运行时的进程。

AppleScript 字典名为 `Transform`。每个命令接收一组文件、`to` 文件夹，返回一组文件。

```applescript
tell application "Transform"
  set made to archive {POSIX file "/Users/me/Photos"} to POSIX file "/Users/me/Desktop"
end tell
```

可以省略 `to`。可以信任非空结果。

## 相关入口

参见，<a href="operations.html">操作</a>。
