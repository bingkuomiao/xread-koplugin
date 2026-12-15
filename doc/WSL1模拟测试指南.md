# WSL1 模拟测试指南（无 VT-x 机器）

> 配套版本 **v0.6.300** · 更新 2026-12-13
> 适用：本机就是 WSL1（`wsl -l -v` 显示 VERSION=1），或机器无 VT-x / 虚拟化被占用，装不了 WSL2。
> 用例在仓库 `tests/`（163 个 case），源码在仓库 `xread.koplugin/`；WSL2 的搭法见 `WSL2模拟测试指南.md`，本文只讲 WSL1 的差异与实测可用路径。

---

## 一、本文的实测环境

| 项 | 值 |
| --- | --- |
| WSL 版本 | **1**（`wsl -l -v` → VERSION 1） |
| 发行版 | Ubuntu 22.04.5 LTS (Jammy) |
| 内核 | `4.4.0-19041-Microsoft`（WSL1 的 NT 内核翻译层，不是真内核） |
| init | `init(Ubuntu)`，**没有 systemd**，`systemctl` 不可用 |
| 文件系统 | `/mnt/c`、`/mnt/d` 是 `drvfs`；`/root` 也落在 NTFS 上 |
| 内存 | 与 Windows 共享（实测 `free -h` 显示 9.8 Gi，随主机变化） |
| 已装依赖 | `Xvfb`、`xdotool`、`convert`/`import`（imagemagick）、`python3`、`curl` |
| KOReader | `/opt/koreader`（模拟器整包解压） |
| 插件部署 | `/opt/koreader/lib/koreader/plugins/xread.koplugin`，`_meta.lua` = 0.6.300 |
| 后端 | `http://127.0.0.1:7777`，WSL 内 `curl` 返回 **200** |
| 实测结论 | Xvfb `:99` 正常出图（1072×1448）；`09_syntax` PASS（141 个 lua，bad=0） |

---

## 二、WSL1 与 WSL2 的关键差异

| 维度 | WSL1 | 对本项目的影响 |
| --- | --- | --- |
| 虚拟化 | 不需要 VT-x，直接翻译 Linux 系统调用 | 老机器 / 虚拟机里也能跑；本项目原本就是因为 B950 无 VT-x 才用 WSL1 |
| 内核 | 微软翻译层（4.4 假内核） | 没有内核模块；`iptables`、`docker`、嵌套虚拟化都不可用 |
| init | 自带 `init(Ubuntu)`，无 systemd | **不能用 `systemctl` 起 Xvfb**，必须 `nohup` 手动拉 |
| 网络 | 与 Windows 共享网络栈 | `localhost` 直通主机和局域网，访问 NAS 不需要端口转发；也不会出现 WSL2 那种 `localhost:6080` 连不上 |
| 文件系统 | 全部走 NTFS（drvfs） | 大量小文件 IO 比 WSL2 的 ext4 慢；`tests/` 全量跑时属正常现象，不是插件问题 |
| 进程生命周期 | Windows 侧会话结束 / 切执行环境，进程随即消失 | 全量必须用 `--resume`，中断后再启动一次接着跑 |
| 内存 | 与主机共享，`.wslconfig` 的 `memory=` 对 WSL1 无效 | 跑全量时 KOReader + Xvfb 会吃掉主机内存，建议别同时开大型应用 |

---

## 三、从零搭建

### 第 1 步：确认 / 装成 WSL1

```powershell
wsl -l -v                      # VERSION 列必须是 1
# 若显示 2，转回 1（不需要 VT-x）：
wsl --set-version Ubuntu 1
# 全新安装时先设默认版本再装发行版：
wsl --set-default-version 1
wsl --install -d Ubuntu-22.04
```

进入后确认：

```bash
$ uname -r                   # 4.4.0-19041-Microsoft 这类就是 WSL1
$ ps -p 1 -o comm=            # init(Ubuntu)，不是 systemd
```

### 第 2 步：装依赖（apt，一次就够）

```bash
apt update
apt install -y xvfb xdotool imagemagick x11-utils python3 curl
```

说明：

- `luajit` **不用装**，用 KOReader 自带的 `/opt/koreader/lib/koreader/luajit`；
- `zip` / `unzip` 也**不用装**，打包与校验用例走 Python `zipfile` / `tarfile`；
- `x11-utils` 提供 `xdpyinfo`，排 Xvfb 问题时有用。

### 第 3 步：装 KOReader 模拟器 + 部署插件

```bash
mkdir -p /opt/koreader
tar -xJf /mnt/d/<路径>/koreader.tar.xz -C /opt/koreader
ls /opt/koreader            # 应看到 bin/ lib/ share/

# 部署仓库源码
cd /root/xread-koplugin-src
rm -rf /opt/koreader/lib/koreader/plugins/xread.koplugin
cp -r xread.koplugin /opt/koreader/lib/koreader/plugins/xread.koplugin
grep -m1 version /opt/koreader/lib/koreader/plugins/xread.koplugin/_meta.lua
```

> `10_package_consistency` 会拿**部署目录**和源码、包三方比对，改了源码记得重新 `cp -r` 一次，否则会报 `deploy missing: <文件>`。

### 第 4 步：手动起 Xvfb（WSL1 没有 systemd）

```bash
pkill -f "Xvfb :99" 2>/dev/null
nohup Xvfb :99 -screen 0 1072x1448x24 >/tmp/xvfb99.log 2>&1 &
sleep 2
pgrep -a Xvfb                      # 应看到 Xvfb :99 -screen 0 1072x1448x24

# 验证能出图（灰屏 343B 左右是正常的，说明没崩）
DISPLAY=:99 import -window root /tmp/probe.png
identify /tmp/probe.png            # 1072x1448
```

每次重开 WSL 窗口都要重起一次；写进脚本或和回归命令串在一起最省事。

### 第 5 步：后端凭据

```bash
mkdir -p ~/.config/koreader/settings
cat > ~/.config/koreader/settings/xread.lua <<'EOF'
return {
    base = "http://127.0.0.1:7777",
    username = "<你的账号>",
    password = "<你的密码>",
}
EOF
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:7777/   # 200
```

WSL1 与主机同一网络栈，NAS 地址直接用局域网 IP 即可，不需要 `host.docker.internal` 之类写法。

### 第 6 步：跑回归

```bash
cd /root/xread-koplugin-src/tests

bash run_all.sh --quick        # 先冒烟：09_syntax + 10_package_consistency
bash cases/09_syntax.sh        # 单跑：WSL1 实测 141 lua / bad=0 / PASS
bash run_all.sh --resume       # 全量 161 例，可续跑
```

全量注意：

- 逐用例结果落 `tests/.resume/full.tsv`，中断后**再启动一次**就跳过已 PASS 的；
- 报告在 `tests/reports/<时间戳>/`（不入库）；
- 主机内存紧张时可用 `--only` 分批跑，比如 `bash run_all.sh --only 01_shelf_smoke 02_reading_open 06_home`。

---

## 四、WSL1 上的常见坑

1. **`systemctl` 不存在**：任何“服务化”脚本都会失败。Xvfb、http.server 一律 `nohup ... &` + `pgrep` 确认。
2. **进程随时会被带走**：Windows 侧会话断开、切执行环境、`wsl --shutdown` 都会杀进程。全量必须 `--resume`，不要指望一次跑完 60 分钟。
3. **磁盘 IO 慢**：`tests/` 里大量小文件读写走 NTFS，首轮慢属正常；不要在 `/mnt/c` 下建仓库（更慢），放 `/root` 下。
4. **`localhost` 与端口**：WSL1 共享主机端口，模拟器/Xvfb 无端口问题，如果本机已占用 6080 会直接冲突；7777 是后端端口，必须保持监听，用 `ss -ltnp | grep 6080` 查。
5. **没有 Docker / iptables**：0.7.19 起后端就是本机 `http://127.0.0.1:7777`（WSL1 共享 localhost 可直接连），`webdav_e2e.sh` 无需真 NAS 或容器。
6. **中文与 locale**：实测 `LANG=C.UTF-8`，中文文件名正常；若你的环境是 `POSIX`，先 `export LANG=C.UTF-8`，否则日志与截图文件名可能乱码。
7. **内存没有隔离**：`.wslconfig` 的 `memory` 限制只对 WSL2 生效；跑全量时注意主机剩余内存，必要时关掉浏览器等大占用程序。
8. **`chmod` 语义弱**：drvfs 上权限位是模拟的，脚本从 Windows 拷进来可能丢执行位；统一用 `bash xxx.sh` 调用，别依赖 `./xxx.sh`。

---

## 五、一键自检

把下面存成仓库根目录的 `check-wsl1.sh`，每次搭完环境跑一遍：

```bash
#!/bin/bash
set -u
say() { printf "%-22s %s\n" "$1" "$2"; }

say "WSL 版本" "$(uname -r)"
say "init" "$(ps -p 1 -o comm=)"
for b in Xvfb xdotool import python3 curl; do
    say "$b" "$(command -v "$b" || echo MISSING)"
done
say "KOReader" "$([ -d /opt/koreader ] && echo ok || echo MISSING)"
say "插件版本" "$(grep -m1 -oP '(?<=version = ")[^"]+' \
    /opt/koreader/lib/koreader/plugins/xread.koplugin/_meta.lua 2>/dev/null || echo MISSING)"
say "NAS" "$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://127.0.0.1:7777/ || echo unreachable)"

pkill -f "Xvfb :99" 2>/dev/null
nohup Xvfb :99 -screen 0 1072x1448x24 >/tmp/xvfb99.log 2>&1 &
sleep 2
DISPLAY=:99 import -window root /tmp/probe.png 2>/dev/null \
    && say "Xvfb :99" "$(identify -format '%wx%h' /tmp/probe.png)" \
    || say "Xvfb :99" "FAIL（看 /tmp/xvfb99.log）"

cd "$(dirname "$0")/tests" && bash cases/09_syntax.sh | tail -2
```

期望输出：五项依赖都有路径、KOReader `ok`、插件版本 `0.6.300`、NAS `200`、Xvfb `1072x1448`、`09_syntax` PASS。

---

## 六、与 WSL2 的分工

- 本机（无 VT-x / 已装 WSL1）：日常开发、单用例调试、`--quick` 冒烟、小批量 `--only`。
- 有 VT-x 的机器：全量 161 例、性能用例（82/85）、长稳与内存水位测试，WSL2 的 ext4 与独立内存更稳。
- 两边用的是同一份 `tests/` 与同一个 `run_all.sh`，用例编号、断言、报告格式完全一致，结果可以直接对比。
