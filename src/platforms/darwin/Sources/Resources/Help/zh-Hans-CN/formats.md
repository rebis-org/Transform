# 格式

容器与流决定操作集合：容器可以**列出**、解档，部分容器可以归档或就地编辑。没有订阅时，RAR 读取与 7z 不支持。

<table>
<tr><th>容器</th><th>说明</th></tr>
<tr><td>ZIP</td><td>数据描述符可以流式写入；注释上限 65 535 字节。加密为 ZipCrypto 或 AES-128/192/256；就地编辑要求未加密。</td></tr>
<tr><td>TAR</td><td>读取 ustar、GNU longname 与 pax 报头；typeflags 保留文件、目录与符号链接记录。就地编辑要求未加密。</td></tr>
<tr><td>TGZ / TBZ2 / TXZ / TZST</td><td>外层是流，不支持就地编辑；解档时，解码外层而读取 TAR。</td></tr>
<tr><td>7z</td><td>读取与写入 Paid。报头支持明文、压缩或加密；读取不支持编码报头、外部名称流与附加流。加密条目不支持 solid packing。BCJ 过滤器支持 x86、PowerPC、IA-64、ARM、ARM Thumb、SPARC、ARM64、RISC-V。</td></tr>
<tr><td>RAR / RAR5</td><td>读取 Paid。支持 RAR5 的密码保护条目，不支持 RAR4 加密与加密报头；每个分卷携带自身外壳，因此卷集按分卷顺序遍历。不支持密码保护卷集。</td></tr>
<tr><td>CPIO</td><td>Binary、odc、newc、crc 可以<b>列出</b>与解档；写入支持 newc、crc 与 odc 子集。没有<b>浏览</b>界面，条目供解档路径使用。</td></tr>
<tr><td>XAR、WIM、SquashFS、Dwarfs</td><td>可以<b>列出</b>、解档与归档；<b>能力</b>由容器决定。</td></tr>
<tr><td>XIP</td><td>XAR 外壳包裹 pbzx 分块流，其以内是 cpio 负载；<b>列出</b>负载条目。</td></tr>
<tr><td>PKG</td><td>XAR 外壳的 Payload 保存包负载；检测根据文件名。</td></tr>
<tr><td>ISO 9660</td><td>解释目录记录；不解释 Rock Ridge 与 Joliet 元数据。不支持多分段文件。</td></tr>
<tr><td>APFS</td><td>写入新的单卷镜像。</td></tr>
</table>

流的参数改变字节，因而决定能否互操作：

- GZIP：报头元数据写入名称、Comment、修改时间、Extra flags、Operating System、文本位、报头 CRC 与 Extra field。
- BZIP2：解码支持随机化块。
- XZ：Check Type、块大小与过滤器（delta 或 x86、PowerPC、IA-64、ARM、ARM Thumb、SPARC、ARM64、RISC-V BCJ）；LZMA 参数集。
- Zstandard：字典文件来自本次运行前从语料训练的结果；寻址帧及其帧大小。
- LZ4：解码支持旧版帧；Block Checksum 与 Content Checksum 是不同层的校验。
- Deflate：Good、Nice、Lazy、Chain、Optimal 与策略。
- BCJ2：解压；Call、Jump、RC 与解包大小。

## 分卷

ZIP 分卷集与 7z 字节分割集在读取器运行之前各自合并为一个归档；因此，打开一个分卷不是打开单个归档，而是把集合还原成读取器期望的单一镜像。GNU TAR 多卷集用 `M` 报头接续在卷边界处截断的成员，读取时，组装。RAR5 根据分卷顺序**列出**与解档；WIM 分割集跨越同级分卷接续。

## 派生

派生扩展名映射到容器：xpi、cbz、jar、apk、aar、ear、war、ipa → ZIP；cbr → RAR；cb7 → 7z；swm → WIM；sqfs → SquashFS。
