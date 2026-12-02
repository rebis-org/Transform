# Mods

Mods require macOS 15 or later; your build can remove the feature. The **app** does not download, install, or update mods.

## Session boundaries and trust

Each active mod runs in its own sandboxed session: an embedded XPC service or a pipe helper. A fallback is available; it does not apply to a mod that is already running.

Mods cannot access the network or your files.

## Limits

"Limits" lists the budgets declared by the mod interface.

Step: divide the span (maximum − minimum) by sixteen and round down. Byte and count rows round down to a power of two; time rows, in milliseconds, round down to a 1-2-5 ladder.

<table>
<tr><th>Row</th><th>Default</th><th>Step</th><th>Range</th></tr>
<tr><td>Heap</td><td>8 MB</td><td>2 MB</td><td>1 MB to 64 MB</td></tr>
<tr><td>Call CPU time</td><td>500 ms</td><td>200 ms</td><td>50 ms to 5 s</td></tr>
<tr><td>Quota CPU time</td><td>300 ms</td><td>200 ms</td><td>0 ms to 5 s</td></tr>
<tr><td>Quota window</td><td>1 s</td><td>2 s</td><td>100 ms to 60 s</td></tr>
<tr><td>Timers</td><td>64</td><td>64</td><td>0 to 1,024</td></tr>
<tr><td>Linear memory</td><td>64 MB</td><td>8 MB</td><td>8 MB to 256 MB</td></tr>
<tr><td>Process memory</td><td>256 MB</td><td>32 MB</td><td>64 MB to 1 GB</td></tr>
<tr><td>Call wall time</td><td>750 ms</td><td>200 ms</td><td>50 ms to 5 s</td></tr>
<tr><td>Module size</td><td>64 MB</td><td>4 MB</td><td>1 MB to 128 MB</td></tr>
<tr><td>Manifest size</td><td>64 KB</td><td>32 KB</td><td>1 B to 1 MB</td></tr>
<tr><td>Source size</td><td>256 KB</td><td>128 KB</td><td>1 B to 4 MB</td></tr>
<tr><td>Listing entries</td><td>4,096</td><td>256</td><td>1 to 7,680</td></tr>
<tr><td>Read size</td><td>1 MB</td><td>512 KB</td><td>4 KB to 16 MB</td></tr>
<tr><td>Read budget</td><td>8 MB</td><td>16 MB</td><td>0 B to 256 MB</td></tr>
<tr><td>Read calls</td><td>256</td><td>256</td><td>0 to 4,096</td></tr>
<tr><td>Label size</td><td>128 B</td><td>16 B</td><td>16 B to 512 B</td></tr>
<tr><td>Active mods</td><td>8</td><td>1</td><td>1 to 32</td></tr>
<tr><td>Failures before disabling</td><td>3</td><td>1</td><td>1 to 16</td></tr>
<tr><td>Pane nodes</td><td>128</td><td>128</td><td>1 to 4,096</td></tr>
</table>
