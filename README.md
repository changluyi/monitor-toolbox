# Kube-OVN Monitor Toolbox

面向客户的抓包与规则采集工具包，开箱即用。

## 功能概览

- 在 OVS Geneve 网卡抓包（仅抓 CoreDNS 相关 DNS 流量）。
- 在 CoreDNS Pod 网卡抓包。
- 对 CoreDNS 所在节点定时采集 datapath/conntrack 规则。
- 日志按大小自动切割（默认 500MB），定时任务每小时执行。

## 目录结构

- `install.sh`：安装并配置定时任务，后台启动监控。
- `uninstall.sh`：停止监控并移除定时任务。
- `tools/`：工具脚本与二进制。
- `monitor-logs/`：运行后生成的日志目录。

## 安装与启动

在 `monitor-toolbox` 目录下执行：

```bash
./install.sh
```

可选参数（安装时生效）：

- `ROTATE_MODE`：日志切割频率（`15min` / `30min` / `hourly`，默认 `hourly`）
- `ROTATE_SIZE_MB`：日志切割大小阈值（默认 `500`）

示例：

```bash
ROTATE_MODE=15min ROTATE_SIZE_MB=200 ./install.sh
```

## 日志保留

默认保留 7 天历史切割日志（仅删除 `*.log.*` 的历史文件，不影响当前写入日志）。  
清理依据为文件的修改时间（mtime），超过 7 天即删除。  
清理任务每天 02:30 执行：  
```
30 2 * * * /usr/local/bin/prune.sh
```

安装完成后将自动：

- 安装 `kubectl-ko / monitor.sh / rotate.sh` 到 `/usr/local/bin`
- 写入 cron 定时任务（每小时一次，500MB 切割）
- 后台启动监控

运行日志（启动过程与脚本输出）在：

```
/tmp/monitor.out
```

## 停止与卸载

```bash
./uninstall.sh
```

会停止监控进程并移除定时任务。

## 日志位置

默认在工具箱目录下：

```
monitor-toolbox/monitor-logs/
```

日志目录结构：

- `geneve_tcpdump/`：OVS Geneve 抓包日志（按节点名分目录）
- `coredns_tcpdump/`：CoreDNS 抓包日志（按节点名分目录）
- `datapath/`：dpctl dump-flows 采集
- `conntrack/`：conntrack 采集

## 使用原理（简述）

- 通过 `kubectl ko tcpdump` 在 OVS 的 geneve 网卡抓包，并过滤 CoreDNS IP + DNS 端口（53/1053）。
- 在 CoreDNS Pod 网卡抓包，收集 DNS 流量。
- 使用 `kubectl ko dpctl` 与 `kubectl ko appctl` 定时采集 datapath 和 conntrack 规则。
- 日志按大小切割（默认 500MB），由 cron 定时执行。
