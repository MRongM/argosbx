# ArgoSBX 一键部署版

基于 [yonggekkk/argosbx](https://github.com/yonggekkk/argosbx) 的复刻版，保留上游署名和 [GPL-3.0 许可](LICENSE)。ArgoSBX 按所选协议启动 sing-box、Xray 或 Cloudflared，支持直连、Cloudflare Argo 临时/固定隧道、WARP 出站，以及 Clash/Mihomo、Sing-box 和聚合订阅。

## VPS 部署

### 一键部署（本复刻版）

在全新 VPS 上以 root 执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/MRongM/argosbx/main/auto.sh)
```

自动模式进行预检、安装内核、配置代理协议和临时 Argo 隧道，并用 systemd 管理服务。仅在验证通过后才输出订阅链接。默认启用不依赖固定域名的协议，包括 VLESS、VMess、Hysteria2、TUIC、AnyTLS、Shadowsocks、SOCKS5 和 Snell；固定 Argo 隧道与需要域名证书的模式需自行配置。

- `--dry-run`：只显示部署计划；`--force`：替换已有安装，请先备份。
- `AGSBX_OFF=sopt,snpt`：关闭指定协议；`hypt=8443`：预设 Hysteria2 端口。
- 自动模式会配置 BBR、UDP 端口跳跃和本机防火墙；云服务商安全组仍需自行放行。

### 手动选择协议

打开[上游命令生成器](https://yonggekkk.github.io/argosbx/)，至少选择一个协议；需要让 Clash 导入配置时，勾选**本地 IP 订阅**。参数说明见[上游教程](https://ygkkk.blogspot.com/2025/08/argosb.html)。不要在未核对影响时开启「开放所有端口」选项。临时 Argo 域名可能在重启后变化。

## 订阅与维护

安装后用 `agsbx list` 查看节点及订阅，Clash/Mihomo 使用 `clmi.yaml` 链接。订阅 URL 含令牌，且本地 IP 订阅默认使用 HTTP，请勿公开分享。

| 命令 | 用途 |
| --- | --- |
| `agsbx list` | 查看节点和订阅地址 |
| `agsbx res` | 重启部署 |
| `agsbx upx` / `agsbx ups` / `agsbx upa` | 分别更新 Xray、sing-box、Cloudflared |
| `agsbx del` | 卸载部署 |

## Clash 月度使用量（可选）

[服务端安装与回滚指南](monthly-usage/README.md)：在 Linux VPS 上分别统计本月上传和下载。原订阅链接、YAML 和客户端不用改，不设额度或到期时间；默认部署不会启用。

## 其他部署方式

- Docker 镜像：`ygkkk/argosbx`，构建文件位于 [container](container/)；月度统计指南不覆盖受限容器。
- SAP 单独部署见 [SAP 文档](SAP.md)，不使用上述本地 Clash 订阅统计。

## 测试

```bash
bash -n auto.sh && bash -n argosbx.sh
(cd monthly-usage && python3 -B -m unittest -v test_proxy_monthly)
```
