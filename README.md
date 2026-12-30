# vncbrowser — 常驻浏览器（自托管 Web VNC 一键装）

> 让服务器上的 Chrome **永远活着**：独立虚拟屏幕常驻，浏览器里直接操作，断连 / 注销 / SSH 掉线 / 服务器重启统统不怕。

## 这解决什么问题

你有没有这种经历——

- 用远程桌面（RDP/VNC 会话）在服务器上挂个浏览器干活，**会话一断，浏览器跟着陪葬**
- 会话反复断连后留下僵尸进程，下次登录桌面 1 秒闪退
- 服务器一重启，所有登录态、标签页、挂着下载的页面全部蒸发

**vncbrowser 的解法**：把浏览器从"远程桌面会话"里搬出来，放进一个由 systemd 守护的**独立虚拟屏幕**（Xvnc :1）：

```
systemd (开机自启 + 崩溃自动拉起)
 └─ Xvnc :1 虚拟屏幕 ── 永生,与任何登录会话无关
     ├─ xfce4 桌面
     └─ Chrome(带你的原 profile,登录态/标签页原样)  ← 24/7 在役
              ▲
   你从浏览器打开 noVNC 网页 → 双层门 → 随便操作 → 关窗口走人
   (你断开 ≠ 浏览器死,它继续跑)
```

| 场景 | 传统 RDP 会话里的浏览器 | vncbrowser |
|---|---|---|
| 关掉远程窗口 | 活(但留下僵尸隐患) | 活 ✓ |
| **注销** | 死 ✗ | 活 ✓ |
| 会话崩溃/反复重连 | 死 + 僵尸会话病 ✗ | 活(根本不住在会话里) ✓ |
| **服务器重启** | 死 ✗ | **systemd 自动拉起** ✓ |
| 客户端 | 要装 RDP/VNC 客户端 | **浏览器直接开** ✓ |

## 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/hujianq1/vncbrowser/refs/heads/main/vncbrowser-install-pub.sh -o /tmp/vb.sh
sudo bash /tmp/vb.sh
```

> ⚠ 别用 `curl | sudo bash` 直通——脚本是交互向导，需要真终端接收输入。

### 向导会做什么

1. **自动扫描**本机 nginx 里的 443 域名，列菜单让你按编号选
2. 没装 nginx？→ **裸机引导**：打印 Cloudflare 加解析的步骤（含"小云朵要点灰"提醒）和两条路线
3. 装三件套（TigerVNC + noVNC + websockify）→ 生成随机 VNC 密码 → 建 systemd 双服务
4. **第一层门现场设置**：basic auth 账号密码（输入不回显，≥6 位）
5. 挂到 nginx（复用或新建站点 + 自动签 Let's Encrypt 证书）→ 逐项自检 → 打印入口和密码

### 静默模式（自动化/重复部署）

```bash
sudo bash vncbrowser-install.sh -d srv.example.com \
     [-c /etc/nginx/sites-available/某配置] \
     [-u 用户名] \
     [-a /etc/nginx/htpasswd-某文件]
```

## 安装完成后

```
═══════════════ 安装完成 ═══════════════
  入口: https://你的域名/novnc/vnc.html?path=novnc/websockify&autoconnect=true
        (⚠ 必须带 ?path=novnc/websockify — 子路径坑,不带会报"无法连接")
  第一道门: basic auth (安装时你自己设的)
  第二道门: VNC 密码 = xxxxx  (只显示这一次,当场抄走)
```

- 双门全过 → 直接看到 xfce 桌面 + 你的 Chrome（原 profile 登录态/标签页全在）
- 右上角齿轮可调画质；卡就调低压缩质量/颜色深度
- noVNC 页面支持剪贴板同步、文件传输、全屏

## 安装了什么

| 组件 | 端口 | 说明 |
|---|---|---|
| `vncbrowser.service` | Xvnc :1 → 127.0.0.1:5901 | 虚拟屏幕 + xfce + Chrome 自启，崩溃 5 秒自动拉起 |
| `novnc-web.service` | 127.0.0.1:6080 | websockify 把 noVNC 网页流量桥接进 5901 |
| nginx `location /novnc/` | 443 对外 | **唯一公网入口**，basic auth + WebSocket upgrade |
| Chrome profile | 用户家目录 | 沿用原 profile，**不重新登录任何网站** |

两个端口都只绑 127.0.0.1——公网只开 nginx 443 一扇门（双门禁）。不碰 iptables/nftables，不改云安全组。

## 卸载

```bash
sudo systemctl disable --now vncbrowser novnc-web
sudo rm -f /etc/systemd/system/{vncbrowser,novnc-web}.service /usr/local/bin/vncbrowser-start.sh
# nginx 的 /novnc/ location 块按注释标记手动删(有 .bak-vnc 备份)
```

浏览器 profile / 登录态**原样保留**。

## 实战踩坑史（都已写进脚本防御）

| 坑 | 症状 | 脚本防御 |
|---|---|---|
| 孤儿 Chrome 占 SingletonLock | 装完 Chrome 静默消失，26 个进程几分钟后只剩 1 | 启动脚本前置 `pkill` 旧 Chrome + 删锁 |
| Chrome 主进程名是 wrapper 的 `exec -a` | 按 `/opt/.../chrome` 数主进程永远是 0，验收误报 | 验证口径锚 `^/usr/bin/google-chrome` |
| 裸 Xvnc 不认 `-FixedDesktopSizes` | 服务 crash-loop，日志一屏用法报错 | 永不添加该参数 |
| nginx 锚点插进 80 重定向块 | 443 侧无门禁，200 直通裸奔 | python 只认 `listen 443` 块 + `nginx -t` 失败自动回滚 |
| noVNC 子路径 WS 连不上 | 页面能开，点"连接"报"无法连接到服务器" | 入口 URL 强制带 `?path=` 参数 |

## 环境要求

- Ubuntu/Debian（ARM64 / x86_64 均可）
- root
- 已装 nginx 且有 443 域名（没有的话脚本会引导你配 Cloudflare + 证书）
- google-chrome（没装会跳过浏览器自启，只装桌面）
- 内存建议 ≥2GB 空闲（Chrome 吃 1GB+）

## 相关仓库

- [new](https://github.com/hujianq1/new) — VPS 一键脚本合集（AnyTLS / OverTLS / NaïveProxy / Mieru / ShadowQUIC / Brook ＋ 文件柜 / 收藏库）

## License

MIT —— 见 [LICENSE](LICENSE)
