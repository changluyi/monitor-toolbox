#!/bin/bash

# Kube-OVN 监控脚本
# 功能：对 ovs-ovn 的 genev_sys_* 网卡和 coredns pods 抓包

set -e

# ===== 配置参数 =====
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OVS_NAMESPACE="${OVS_NAMESPACE:-kube-system}"
OVS_LABEL="${OVS_LABEL:-app=ovs}"
DNS_NAMESPACE="${DNS_NAMESPACE:-kube-system}"
DNS_LABEL="${DNS_LABEL:-k8s-app=kube-dns}"
DNS_INTERFACE="${DNS_INTERFACE:-eth0}"
GENEVE_INTERFACE="${GENEVE_INTERFACE:-genev_sys_6081}"
TCPDUMP_ARGS="${TCPDUMP_ARGS:--nnve}"
LOG_DIR="${LOG_DIR:-$SCRIPT_DIR/../monitor-logs}"
DURATION="${DURATION:-0}"                  # 抓包时长（秒），0 表示无限抓包
DUMP_INTERVAL_SECONDS="${DUMP_INTERVAL_SECONDS:-5}"

# 监控日志目录
MONITOR_LOG_DIR="$LOG_DIR"
PID_DIR="$MONITOR_LOG_DIR/pids"
PID_FILE="$PID_DIR/monitor.pids"

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

declare -a BG_PIDS=()
declare -a BG_NAMES=()

log_info() {
    echo -e "${GREEN}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2
}

start_bg() {
    local name=$1
    shift

    "$@" &
    BG_PIDS+=("$!")
    BG_NAMES+=("$name")

    echo "$! $name" >> "$PID_FILE"
}

wait_all() {
    local idx
    local failed=0

    for idx in "${!BG_PIDS[@]}"; do
        local pid="${BG_PIDS[$idx]}"
        local name="${BG_NAMES[$idx]}"
        if ! wait "$pid"; then
            log_error "后台任务失败: $name"
            failed=1
        fi
    done

    if [ "$failed" -ne 0 ]; then
        exit 1
    fi
}

# 检查 kubectl ko 命令是否可用
check_kubectl_ko() {
    if ! kubectl ko 2>&1 | grep -q "tcpdump"; then
        log_error "kubectl ko 插件未安装，请先安装 kube-ovn kubectl 插件"
        return 1
    fi
}

# 获取 coredns pods 的 IP 地址
get_coredns_ips() {
    log_info "正在获取 ${DNS_NAMESPACE} 命名空间下标签为 ${DNS_LABEL} 的 pod IP..."

    local ips
    ips=$(kubectl get pod -n "$DNS_NAMESPACE" -l "$DNS_LABEL" -o jsonpath='{.items[*].status.podIP}' 2>/dev/null || echo "")

    if [ -z "$ips" ]; then
        log_error "未找到 coredns pods 的 IP 地址"
        return 1
    fi

    echo "$ips"
}

# 获取 coredns pods
get_coredns_pods() {
    log_info "正在获取 ${DNS_NAMESPACE} 命名空间下标签为 ${DNS_LABEL} 的 pod..."

    local pods
    pods=$(kubectl get pod -n "$DNS_NAMESPACE" -l "$DNS_LABEL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")

    if [ -z "$pods" ]; then
        log_error "未找到任何符合条件的 coredns pod"
        return 1
    fi

    echo "$pods"
}

# 获取 coredns pods 所在的节点
get_coredns_nodes() {
    local pod_name=$1

    local node
    node=$(kubectl get pod -n "$DNS_NAMESPACE" "$pod_name" -o jsonpath='{.spec.nodeName}' 2>/dev/null || echo "")

    if [ -z "$node" ]; then
        log_error "未获取到 pod $pod_name 的节点信息"
        return 1
    fi

    echo "$node"
}

# 获取 pod 所在节点
get_pod_node() {
    local namespace=$1
    local pod_name=$2

    local node
    node=$(kubectl get pod -n "$namespace" "$pod_name" -o jsonpath='{.spec.nodeName}' 2>/dev/null || echo "")

    if [ -z "$node" ]; then
        log_error "未获取到 pod $pod_name 的节点信息"
        return 1
    fi

    echo "$node"
}

# 获取 pod 的 IP
get_pod_ip() {
    local namespace=$1
    local pod_name=$2

    local ip
    ip=$(kubectl get pod -n "$namespace" "$pod_name" -o jsonpath='{.status.podIP}' 2>/dev/null || echo "")

    if [ -z "$ip" ]; then
        log_error "未获取到 pod $pod_name 的 IP"
        return 1
    fi

    echo "$ip"
}

# 获取所有 coredns pods 所在节点列表（去重）
get_coredns_nodes_list() {
    log_info "正在获取 ${DNS_NAMESPACE} 命名空间下 coredns pods 所在节点..."

    local nodes
    nodes=$(kubectl get pod -n "$DNS_NAMESPACE" -l "$DNS_LABEL" -o jsonpath='{.items[*].spec.nodeName}' 2>/dev/null || echo "")

    if [ -z "$nodes" ]; then
        log_error "未获取到 coredns pods 的节点列表"
        return 1
    fi

    echo "$nodes" | tr ' ' '\n' | sort -u | xargs
}

# 获取 ovs pods
get_ovs_pods() {
    log_info "正在获取 ${OVS_NAMESPACE} 命名空间下标签为 ${OVS_LABEL} 的 pod..."

    local pods
    pods=$(kubectl get pod -n "$OVS_NAMESPACE" -l "$OVS_LABEL" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")

    if [ -z "$pods" ]; then
        log_error "未找到任何符合条件的 ovs pod"
        return 1
    fi

    echo "$pods"
}

# 获取与 coredns pods 所在节点匹配的 ovs pods
get_ovs_pods_on_coredns_nodes() {
    local nodes
    nodes=$(get_coredns_nodes_list) || return 1

    local ovs_pods
    ovs_pods=$(kubectl get pod -n "$OVS_NAMESPACE" -l "$OVS_LABEL" -o jsonpath='{range .items[*]}{.metadata.name}{"|"}{.spec.nodeName}{"\n"}{end}' 2>/dev/null || echo "")

    if [ -z "$ovs_pods" ]; then
        log_error "未找到任何符合条件的 ovs pod"
        return 1
    fi

    local filtered=""
    local node
    for node in $nodes; do
        filtered="$filtered $(echo "$ovs_pods" | awk -F'|' -v n="$node" '$2==n {print $1}')"
    done

    filtered=$(echo "$filtered" | xargs)
    if [ -z "$filtered" ]; then
        log_warn "未找到与 coredns 节点匹配的 ovs pod"
        return 1
    fi

    echo "$filtered"
}

# 获取 pod 的 genev_sys_* 网卡
get_genev_sys_iface() {
    local pod_name=$1

    if [ -n "$GENEVE_INTERFACE" ]; then
        echo "$GENEVE_INTERFACE"
        return 0
    fi

    # 直接列出网卡，找到 genev_sys_ 开头的任意一个
    local iface
    iface=$(kubectl exec -n "$OVS_NAMESPACE" "$pod_name" -- ls /sys/class/net 2>/dev/null | grep genev_sys_ | head -1 || echo "")

    if [ -z "$iface" ]; then
        return 1
    fi

    echo "$iface"
}

# 执行 dpctl dump-flows
run_dpctl_dump() {
    local pod_name=$1
    local pod_ip=$2

    # 获取 coredns pod 所在节点
    local node
    node=$(get_coredns_nodes "$pod_name") || return 1

    # 生成日志文件名（带时分秒）
    local datetime
    datetime=$(date '+%Y-%m-%d-%H-%M-%S')
    local log_file="$MONITOR_LOG_DIR/datapath/${node}/dpctl-${datetime}.log"

    mkdir -p "$(dirname "$log_file")"

    log_info "开始对节点 $node (CoreDNS IP: $pod_ip) 执行 dump-flows..."

    # 记录开始时间（用于时长控制）
    local start_time
    start_time=$(date +%s)

    # 按固定间隔执行
    while true; do
        {
            echo "# ===== dpctl dump-flows - $(date '+%Y-%m-%d %H:%M:%S') ====="
            echo "# Node: $node"
            echo "# CoreDNS IP: $pod_ip"
            echo ""
            kubectl ko dpctl "$node" dump-flows 2>&1 | grep "$pod_ip" || echo "No flows found for $pod_ip"
            echo ""
            echo "======================================"
            echo ""
        } >> "$log_file"

        # 检查是否超时
        if [ "$DURATION" -gt 0 ]; then
            local current_time
            current_time=$(date +%s)
            local elapsed=$((current_time - start_time))
            if [ $elapsed -ge $DURATION ]; then
                log_info "dpctl dump-flows 达到指定时长 ${DURATION} 秒"
                break
            fi
        fi

        sleep "$DUMP_INTERVAL_SECONDS"
    done
}

# 执行 conntrack dump
run_conntrack_dump() {
    local pod_name=$1
    local pod_ip=$2

    # 获取 coredns pod 所在节点
    local node
    node=$(get_coredns_nodes "$pod_name") || return 1

    # 生成日志文件名（带时分秒）
    local datetime
    datetime=$(date '+%Y-%m-%d-%H-%M-%S')
    local log_file="$MONITOR_LOG_DIR/conntrack/${node}/conntrack-${datetime}.log"

    mkdir -p "$(dirname "$log_file")"

    log_info "开始对节点 $node (CoreDNS IP: $pod_ip) 执行 dump-conntrack..."

    # 记录开始时间（用于时长控制）
    local start_time
    start_time=$(date +%s)

    # 按固定间隔执行
    while true; do
        {
            echo "# ===== conntrack dump - $(date '+%Y-%m-%d %H:%M:%S') ====="
            echo "# Node: $node"
            echo "# CoreDNS IP: $pod_ip"
            echo ""
            kubectl ko appctl "$node" dpctl/dump-conntrack 2>&1 | grep "$pod_ip" || echo "No conntrack entries for $pod_ip"
            echo ""
            echo "======================================"
            echo ""
        } >> "$log_file"

        # 检查是否超时
        if [ "$DURATION" -gt 0 ]; then
            local current_time
            current_time=$(date +%s)
            local elapsed=$((current_time - start_time))
            if [ $elapsed -ge $DURATION ]; then
                log_info "conntrack dump 达到指定时长 ${DURATION} 秒"
                break
            fi
        fi

        sleep "$DUMP_INTERVAL_SECONDS"
    done
}

# 创建日志目录结构
setup_log_dirs() {
    mkdir -p "$MONITOR_LOG_DIR/geneve_tcpdump"
    mkdir -p "$MONITOR_LOG_DIR/coredns_tcpdump"
    mkdir -p "$MONITOR_LOG_DIR/datapath"
    mkdir -p "$MONITOR_LOG_DIR/conntrack"
    mkdir -p "$PID_DIR"
}

# 执行 tcpdump 抓包（ovs pod 的 genev_sys_* 网卡）
run_ovs_tcpdump() {
    local pod_name=$1
    local genev_iface=$2
    local coredns_ips=$3

    # 生成日志文件名（带时分秒）
    local datetime
    datetime=$(date '+%Y-%m-%d-%H-%M-%S')
    local node
    node=$(get_pod_node "$OVS_NAMESPACE" "$pod_name") || return 1

    local log_file="$MONITOR_LOG_DIR/geneve_tcpdump/${node}/tcpdump-${datetime}.log"

    mkdir -p "$(dirname "$log_file")"

    # 构建 host 过滤器（多个 IP 用 or 连接）
    local host_filter=""
    local first=true
    for ip in $coredns_ips; do
        if $first; then
            host_filter="host $ip"
            first=false
        else
            host_filter="$host_filter or host $ip"
        fi
    done

    # 端口过滤（DNS: 53/1053）
    local port_filter="(port 53 or port 1053)"
    local full_filter="(${host_filter}) and ${port_filter}"

    log_info "开始对 ovs pod $pod_name 的 $genev_iface 网卡抓包..."
    log_info "过滤条件: $full_filter"

    # 直接在 kubectl exec 中执行命令
    if [ "$DURATION" -gt 0 ]; then
        log_info "抓包时长: ${DURATION} 秒，日志文件: $log_file"
        {
            echo "# ===== tcpdump - $(date '+%Y-%m-%d %H:%M:%S') ====="
            echo "# Pod: $pod_name"
            echo "# Interface: $genev_iface"
            echo "# Filter: $full_filter"
            echo ""
            timeout "${DURATION}s" kubectl ko tcpdump "${OVS_NAMESPACE}/${pod_name}" -i "${genev_iface}" ${TCPDUMP_ARGS} "${full_filter}" 2>&1 >> "$log_file"
        } 2>/dev/null
    else
        log_info "持续抓包，日志文件: $log_file"
        {
            echo "# ===== tcpdump - $(date '+%Y-%m-%d %H:%M:%S') ====="
            echo "# Pod: $pod_name"
            echo "# Interface: $genev_iface"
            echo "# Filter: $full_filter"
            echo ""
            kubectl ko tcpdump "${OVS_NAMESPACE}/${pod_name}" -i "${genev_iface}" ${TCPDUMP_ARGS} "${full_filter}" 2>&1 >> "$log_file"
        } 2>/dev/null
    fi

    local exit_code=$?

    if [ $exit_code -eq 0 ] || [ $exit_code -eq 124 ]; then
        local actual_size
        actual_size=$(du -h "$log_file" 2>/dev/null | cut -f1 || echo "unknown")
        log_info "抓包完成: $log_file (大小: $actual_size)"
    else
        log_error "抓包失败，退出码: $exit_code"
        return $exit_code
    fi
}

# 执行 tcpdump 抓包（coredns pod）
run_coredns_tcpdump() {
    local pod_name=$1

    # 生成日志文件名（带时分秒）
    local datetime
    datetime=$(date '+%Y-%m-%d-%H-%M-%S')
    local node
    node=$(get_pod_node "$DNS_NAMESPACE" "$pod_name") || return 1

    local log_file="$MONITOR_LOG_DIR/coredns_tcpdump/${node}/tcpdump-${datetime}.log"

    mkdir -p "$(dirname "$log_file")"

    log_info "开始对 coredns pod $pod_name 的 $DNS_INTERFACE 网卡抓包..."

    # 直接执行命令
    if [ "$DURATION" -gt 0 ]; then
        log_info "抓包时长: ${DURATION} 秒，日志文件: $log_file"
        {
            echo "# ===== tcpdump - $(date '+%Y-%m-%d %H:%M:%S') ====="
            echo "# Pod: $pod_name"
            echo "# Interface: $DNS_INTERFACE"
            echo ""
            timeout "${DURATION}s" kubectl ko tcpdump "${DNS_NAMESPACE}/${pod_name}" -i "${DNS_INTERFACE}" ${TCPDUMP_ARGS} 2>&1 >> "$log_file"
        }
    else
        log_info "持续抓包，日志文件: $log_file"
        {
            echo "# ===== tcpdump - $(date '+%Y-%m-%d %H:%M:%S') ====="
            echo "# Pod: $pod_name"
            echo "# Interface: $DNS_INTERFACE"
            echo ""
            kubectl ko tcpdump "${DNS_NAMESPACE}/${pod_name}" -i "${DNS_INTERFACE}" ${TCPDUMP_ARGS} 2>&1 >> "$log_file"
        }
    fi

    local exit_code=$?

    if [ $exit_code -eq 0 ] || [ $exit_code -eq 124 ]; then
        local actual_size
        actual_size=$(du -h "$log_file" 2>/dev/null | cut -f1 || echo "unknown")
        log_info "抓包完成: $log_file (大小: $actual_size)"
    else
        log_error "抓包失败，退出码: $exit_code"
        return $exit_code
    fi
}

# 显示帮助
show_help() {
    echo ""
    echo "用法: $0 [选项]"
    echo ""
    echo "选项:"
    echo "  -d, --duration N    抓包时长（秒），默认无限（0）"
    echo "  -o, --output DIR   日志输出目录，默认 ./monitor-logs"
    echo ""
    echo "说明:"
    echo "  - 对 ovs-ovn pods 的 genev_sys_* 网卡抓包（过滤 coredns IP）"
    echo "  - 对 coredns pods 的网卡抓包（所有流量）"
    echo "  - 对 coredns pods 所在节点执行 dump-flows 和 dump-conntrack（每 10 秒一次）"
    echo ""
    echo "示例:"
    echo "  $0                    # 无限抓包"
    echo "  $0 -d 300             # 抓包 5 分钟"
    echo ""
}

# 解析参数
while [[ $# -gt 0 ]]; do
    case $1 in
        -d|--duration)
            DURATION="$2"
            shift 2
            ;;
        -o|--output)
            LOG_DIR="$2"
            shift 2
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            show_help
            exit 1
            ;;
    esac
done

# 主函数
main() {
    log_info "======================================"
    log_info "Kube-OVN 监控工具"
    log_info "======================================"

    # 检查命令
    check_kubectl_ko || exit 1

    # 获取 coredns IP
    local coredns_ips
    coredns_ips=$(get_coredns_ips) || exit 1
    log_info "CoreDNS IPs: $coredns_ips"

    # 获取 coredns pods
    local coredns_pods
    coredns_pods=$(get_coredns_pods) || exit 1
    log_info "CoreDNS Pods: $coredns_pods"

    # 获取 ovs pods（仅取 coredns 所在节点）
    local ovs_pods
    ovs_pods=$(get_ovs_pods_on_coredns_nodes) || exit 1
    log_info "OVS Pods (CoreDNS nodes): $ovs_pods"

    # 创建日志目录
    setup_log_dirs
    : > "$PID_FILE"

    # 抓取 ovs pods 的 genev_sys_* 网卡
    log_info "======================================"
    log_info "开始抓取 OVS pods 流量..."
    log_info "======================================"

    local pod_count=0
    for pod in $ovs_pods; do
        pod_count=$((pod_count + 1))
        log_info "[$pod_count/$(echo $ovs_pods | wc -w)] 处理 pod: $pod"

        # 获取 genev_sys_* 网卡
        local genev_iface
        genev_iface=$(get_genev_sys_iface "$pod")
        if [ -n "$genev_iface" ]; then
            start_bg "ovs-tcpdump/$pod" run_ovs_tcpdump "$pod" "$genev_iface" "$coredns_ips"
        else
            log_warn "跳过 pod $pod（未找到 genev_sys_* 网卡）"
        fi
    done

    # 抓取 coredns pods
    log_info ""
    log_info "======================================"
    log_info "开始抓取 CoreDNS pods 流量..."
    log_info "======================================"

    pod_count=0
    for pod in $coredns_pods; do
        pod_count=$((pod_count + 1))
        log_info "[$pod_count/$(echo $coredns_pods | wc -w)] 处理 pod: $pod"
        start_bg "coredns-tcpdump/$pod" run_coredns_tcpdump "$pod"
    done

    # 执行 dump-flows 和 dump-conntrack
    log_info ""
    log_info "======================================"
    log_info "开始执行 dump-flows 和 dump-conntrack（每 ${DUMP_INTERVAL_SECONDS} 秒一次）..."
    log_info "======================================"

    # 获取每个 coredns pod 的 IP 并执行 dpctl
    for pod in $coredns_pods; do
        local pod_ip
        pod_ip=$(get_pod_ip "$DNS_NAMESPACE" "$pod") || continue
        log_info "处理 pod: $pod (IP: $pod_ip)"
        start_bg "dpctl/$pod" run_dpctl_dump "$pod" "$pod_ip"
    done

    # 获取每个 coredns pod 的 IP 并执行 conntrack dump
    for pod in $coredns_pods; do
        local pod_ip
        pod_ip=$(get_pod_ip "$DNS_NAMESPACE" "$pod") || continue
        log_info "处理 pod: $pod (IP: $pod_ip)"
        start_bg "conntrack/$pod" run_conntrack_dump "$pod" "$pod_ip"
    done

    # 等待所有后台任务完成
    wait_all

    log_info ""
    log_info "======================================"
    log_info "所有监控任务已完成！"
    log_info "日志目录: $MONITOR_LOG_DIR"
    log_info "======================================"

    # 输出日志摘要
    echo ""
    log_info "日志文件摘要:"
    find "$MONITOR_LOG_DIR" -name "*.log" -type f -exec ls -lh {} \; 2>/dev/null | awk '{print $5, $9}'
}

main "$@"
