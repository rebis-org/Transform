# 模组

模组需要 macOS 15 或更高版本；你的构建可以移除该功能。**程序**不下载、安装或更新模组。

## 会话边界与信任

每个活动模组在自己的沙盒会话中运行：嵌入式 XPC 服务或管道 helper。可以回退；不对运行时的模组发生效力。

模组不可以访问网络，不可以访问你的文件。

## 限制

“限制”列出模组接口声明的预算。

步长：区间跨度（最大值 − 最小值）除以十六并向下取整。字节与计数行向下取整到 2 的幂；时间行（毫秒）向下取整到 1‑2‑5 阶梯。

<table>
<tr><th>行</th><th>默认值</th><th>步长</th><th>区间</th></tr>
<tr><td>堆</td><td>8 MB</td><td>2 MB</td><td>1 MB 至 64 MB</td></tr>
<tr><td>调用 CPU 时间</td><td>500 ms</td><td>200 ms</td><td>50 ms 至 5 秒</td></tr>
<tr><td>配额 CPU 时间</td><td>300 ms</td><td>200 ms</td><td>0 ms 至 5 秒</td></tr>
<tr><td>配额窗口</td><td>1 秒</td><td>2 秒</td><td>100 ms 至 60 秒</td></tr>
<tr><td>定时器</td><td>64</td><td>64</td><td>0 至 1,024</td></tr>
<tr><td>线性内存</td><td>64 MB</td><td>8 MB</td><td>8 MB 至 256 MB</td></tr>
<tr><td>进程内存</td><td>256 MB</td><td>32 MB</td><td>64 MB 至 1 GB</td></tr>
<tr><td>调用实际时间</td><td>750 ms</td><td>200 ms</td><td>50 ms 至 5 秒</td></tr>
<tr><td>模块大小</td><td>64 MB</td><td>4 MB</td><td>1 MB 至 128 MB</td></tr>
<tr><td>清单大小</td><td>64 KB</td><td>32 KB</td><td>1 B 至 1 MB</td></tr>
<tr><td>源文件大小</td><td>256 KB</td><td>128 KB</td><td>1 B 至 4 MB</td></tr>
<tr><td>列表条目</td><td>4,096</td><td>256</td><td>1 至 7,680</td></tr>
<tr><td>读取大小</td><td>1 MB</td><td>512 KB</td><td>4 KB 至 16 MB</td></tr>
<tr><td>读取预算</td><td>8 MB</td><td>16 MB</td><td>0 B 至 256 MB</td></tr>
<tr><td>读取次数</td><td>256</td><td>256</td><td>0 至 4,096</td></tr>
<tr><td>标签大小</td><td>128 B</td><td>16 B</td><td>16 B 至 512 B</td></tr>
<tr><td>启用的模组</td><td>8</td><td>1</td><td>1 至 32</td></tr>
<tr><td>停用之前的失败次数</td><td>3</td><td>1</td><td>1 至 16</td></tr>
<tr><td>面板节点</td><td>128</td><td>128</td><td>1 至 4,096</td></tr>
</table>
