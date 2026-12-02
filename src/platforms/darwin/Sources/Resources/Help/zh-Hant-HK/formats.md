# 格式

容器與流決定操作集合：容器可以**列出**、解檔，部分容器可以歸檔或就地編輯。沒有訂閲時，RAR 讀取與 7z 不支持。

<table>
<tr><th>容器</th><th>説明</th></tr>
<tr><td>ZIP</td><td>數據描述符可以流式寫入；註釋上限 65 535 字節。加密為 ZipCrypto 或 AES-128/192/256；就地編輯要求未加密。</td></tr>
<tr><td>TAR</td><td>讀取 ustar、GNU longname 與 pax 報頭；typeflags 保留文件、目錄與符號鏈接記錄。就地編輯要求未加密。</td></tr>
<tr><td>TGZ / TBZ2 / TXZ / TZST</td><td>外層是流，不支持就地編輯；解檔時，解碼外層而讀取 TAR。</td></tr>
<tr><td>7z</td><td>讀取與寫入 Paid。報頭支持明文、壓縮或加密；讀取不支持編碼報頭、外部名稱流與附加流。加密條目不支持 solid packing。BCJ 過濾器支持 x86、PowerPC、IA-64、ARM、ARM Thumb、SPARC、ARM64、RISC-V。</td></tr>
<tr><td>RAR / RAR5</td><td>讀取 Paid。支持 RAR5 的密碼保護條目，不支持 RAR4 加密與加密報頭；每個分卷攜帶自身外殼，因此卷集按分卷順序遍歷。不支持密碼保護卷集。</td></tr>
<tr><td>CPIO</td><td>Binary、odc、newc、crc 可以<b>列出</b>與解檔；寫入支持 newc、crc 與 odc 子集。沒有<b>瀏覽</b>界面，條目供解檔路徑使用。</td></tr>
<tr><td>XAR、WIM、SquashFS、Dwarfs</td><td>可以<b>列出</b>、解檔與歸檔；<b>能力</b>由容器決定。</td></tr>
<tr><td>XIP</td><td>XAR 外殼包裹 pbzx 分塊流，其以內是 cpio 負載；<b>列出</b>負載條目。</td></tr>
<tr><td>PKG</td><td>XAR 外殼的 Payload 保存包負載；檢測根據文件名。</td></tr>
<tr><td>ISO 9660</td><td>解釋目錄記錄；不解釋 Rock Ridge 與 Joliet 元數據。不支持多分段文件。</td></tr>
<tr><td>APFS</td><td>寫入新的單卷鏡像。</td></tr>
</table>

流的參數改變字節，因而決定能否互操作：

- GZIP：報頭元數據寫入名稱、Comment、修改時間、Extra flags、Operating System、文本位、報頭 CRC 與 Extra field。
- BZIP2：解碼支持隨機化塊。
- XZ：Check Type、塊大小與過濾器（delta 或 x86、PowerPC、IA-64、ARM、ARM Thumb、SPARC、ARM64、RISC-V BCJ）；LZMA 參數集。
- Zstandard：字典文件來自本次運行前從語料訓練的結果；尋址幀及其幀大小。
- LZ4：解碼支持舊版幀；Block Checksum 與 Content Checksum 是不同層的校驗。
- Deflate：Good、Nice、Lazy、Chain、Optimal 與策略。
- BCJ2：解壓；Call、Jump、RC 與解包大小。

## 分卷

ZIP 分卷集與 7z 字節分割集在讀取器運行之前各自合併為一個歸檔；因此，打開一個分卷不是打開單個歸檔，而是把集合還原成讀取器期望的單一鏡像。GNU TAR 多卷集用 `M` 報頭接續在卷邊界處截斷的成員，讀取時，組裝。RAR5 根據分卷順序**列出**與解檔；WIM 分割集跨越同級分卷接續。

## 派生

派生擴展名映射到容器：xpi、cbz、jar、apk、aar、ear、war、ipa → ZIP；cbr → RAR；cb7 → 7z；swm → WIM；sqfs → SquashFS。
