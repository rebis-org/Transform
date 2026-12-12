# 模組

模組需要 macOS 15 或更高版本；你的構建可以移除該功能。**程式**不下載、安裝或更新模組。

## 會話邊界與信任

每個活動模組在自己的沙盒會話中執行：嵌入式 XPC 服務或管道 helper。可以回退；不對執行時的模組發生效力。

模組不可以訪問網路，不可以訪問你的檔案。

## 限制

“限制”列出模組介面宣告的預算。

步長：區間跨度（最大值 − 最小值）除以十六並向下取整。位元組與計數行向下取整到 2 的冪；時間行（毫秒）向下取整到 1‑2‑5 階梯。

<table>
<tr><th>行</th><th>預設值</th><th>步長</th><th>區間</th></tr>
<tr><td>堆</td><td>8 MB</td><td>2 MB</td><td>1 MB 至 64 MB</td></tr>
<tr><td>呼叫 CPU 時間</td><td>500 ms</td><td>200 ms</td><td>50 ms 至 5 秒</td></tr>
<tr><td>配額 CPU 時間</td><td>300 ms</td><td>200 ms</td><td>0 ms 至 5 秒</td></tr>
<tr><td>配額視窗</td><td>1 秒</td><td>2 秒</td><td>100 ms 至 60 秒</td></tr>
<tr><td>定時器</td><td>64</td><td>64</td><td>0 至 1,024</td></tr>
<tr><td>線性記憶體</td><td>64 MB</td><td>8 MB</td><td>8 MB 至 256 MB</td></tr>
<tr><td>程序記憶體</td><td>256 MB</td><td>32 MB</td><td>64 MB 至 1 GB</td></tr>
<tr><td>呼叫實際時間</td><td>750 ms</td><td>200 ms</td><td>50 ms 至 5 秒</td></tr>
<tr><td>模組大小</td><td>64 MB</td><td>4 MB</td><td>1 MB 至 128 MB</td></tr>
<tr><td>清單大小</td><td>64 KB</td><td>32 KB</td><td>1 B 至 1 MB</td></tr>
<tr><td>原始檔大小</td><td>256 KB</td><td>128 KB</td><td>1 B 至 4 MB</td></tr>
<tr><td>列表條目</td><td>4,096</td><td>256</td><td>1 至 7,680</td></tr>
<tr><td>讀取大小</td><td>1 MB</td><td>512 KB</td><td>4 KB 至 16 MB</td></tr>
<tr><td>讀取預算</td><td>8 MB</td><td>16 MB</td><td>0 B 至 256 MB</td></tr>
<tr><td>讀取次數</td><td>256</td><td>256</td><td>0 至 4,096</td></tr>
<tr><td>標籤大小</td><td>128 B</td><td>16 B</td><td>16 B 至 512 B</td></tr>
<tr><td>啟用的模組</td><td>8</td><td>1</td><td>1 至 32</td></tr>
<tr><td>停用之前的失敗次數</td><td>3</td><td>1</td><td>1 至 16</td></tr>
<tr><td>面板節點</td><td>128</td><td>128</td><td>1 至 4,096</td></tr>
</table>
