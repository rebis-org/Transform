# 格式

容器與流決定操作集合：容器可以**列出**、解檔，部分容器可以歸檔或就地編輯。沒有訂閱時，RAR 讀取與 7z 不支援。

<table>
<tr><th>容器</th><th>說明</th></tr>
<tr><td>ZIP</td><td>資料描述符可以流式寫入；註釋上限 65 535 位元組。加密為 ZipCrypto 或 AES-128/192/256；就地編輯要求未加密。</td></tr>
<tr><td>TAR</td><td>讀取 ustar、GNU longname 與 pax 報頭；typeflags 保留檔案、目錄與符號連結記錄。就地編輯要求未加密。</td></tr>
<tr><td>TGZ / TBZ2 / TXZ / TZST</td><td>外層是流，不支援就地編輯；解檔時，解碼外層而讀取 TAR。</td></tr>
<tr><td>7z</td><td>讀取與寫入 Paid。報頭支援明文、壓縮或加密；讀取不支援編碼報頭、外部名稱流與附加流。加密條目不支援 solid packing。BCJ 過濾器支援 x86、PowerPC、IA-64、ARM、ARM Thumb、SPARC、ARM64、RISC-V。</td></tr>
<tr><td>RAR / RAR5</td><td>讀取 Paid。支援 RAR5 的密碼保護條目，不支援 RAR4 加密與加密報頭；每個分卷攜帶自身外殼，因此卷集按分卷順序遍歷。不支援密碼保護卷集。</td></tr>
<tr><td>CPIO</td><td>Binary、odc、newc、crc 可以<b>列出</b>與解檔；寫入支援 newc、crc 與 odc 子集。沒有<b>瀏覽</b>介面，條目供解檔路徑使用。</td></tr>
<tr><td>XAR、WIM、SquashFS、Dwarfs</td><td>可以<b>列出</b>、解檔與歸檔；<b>能力</b>由容器決定。</td></tr>
<tr><td>XIP</td><td>XAR 外殼包裹 pbzx 分塊流，其以內是 cpio 負載；<b>列出</b>負載條目。</td></tr>
<tr><td>PKG</td><td>XAR 外殼的 Payload 儲存包負載；檢測根據檔名。</td></tr>
<tr><td>ISO 9660</td><td>解釋目錄記錄；不解釋 Rock Ridge 與 Joliet 後設資料。不支援多分段檔案。</td></tr>
<tr><td>APFS</td><td>寫入新的單卷映象。</td></tr>
</table>

流的引數改變位元組，因而決定能否互操作：

- GZIP：報頭後設資料寫入名稱、Comment、修改時間、Extra flags、Operating System、文本位、報頭 CRC 與 Extra field。
- BZIP2：解碼支援隨機化塊。
- XZ：Check Type、塊大小與過濾器（delta 或 x86、PowerPC、IA-64、ARM、ARM Thumb、SPARC、ARM64、RISC-V BCJ）；LZMA 引數集。
- Zstandard：字典檔案來自本次執行前從語料訓練的結果；定址幀及其幀大小。
- LZ4：解碼支援舊版幀；Block Checksum 與 Content Checksum 是不同層的校驗。
- Deflate：Good、Nice、Lazy、Chain、Optimal 與策略。
- BCJ2：解壓；Call、Jump、RC 與解包大小。

## 分卷

ZIP 分卷集與 7z 位元組分割集在讀取器執行之前各自合併為一個歸檔；因此，開啟一個分卷不是開啟單個歸檔，而是把集合還原成讀取器期望的單一映象。GNU TAR 多卷集用 `M` 報頭接續在卷邊界處截斷的成員，讀取時，組裝。RAR5 根據分卷順序**列出**與解檔；WIM 分割集跨越同級分卷接續。

## 派生

派生副檔名對映到容器：xpi、cbz、jar、apk、aar、ear、war、ipa → ZIP；cbr → RAR；cb7 → 7z；swm → WIM；sqfs → SquashFS。
