# 自動化

## 輸入與輸出

一次請求輸入若干文件，並輸入一個資料夾。沒有輸入資料夾時，輸出寫入第一個輸入旁邊。

## 快捷指令與 AppleScript

快捷指令編輯器提供“歸檔”、“解檔”、“壓縮”、“解壓”動作。每個動作接收文件並返回生成的文件。動作需要運行時的進程。

AppleScript 字典名為 `Transform`。每個命令接收一組文件、`to` 資料夾，返回一組文件。

```applescript
tell application "Transform"
  set made to archive {POSIX file "/Users/me/Photos"} to POSIX file "/Users/me/Desktop"
end tell
```

可以省略 `to`。可以信任非空結果。

## 相關入口

參見，<a href="operations.html">操作</a>。
