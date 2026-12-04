# dsh-system-hud

A desktop HUD for DeepSeek Harness on Windows: PC battery, Bluetooth / 2.4G devices, and the sessions that are running — click a session to open it in DSH.

Windows 10/11 桌面上常驻一条三段细条，鼠标停在哪一段只展开对应的那一组胶囊：本机电量、蓝牙 / 2.4G 设备、DSH 在线状态、正在运行的会话和最近完成的一条。点会话行会直接切换到对应的 DSH 会话。

> Windows 10/11 · DeepSeek Harness 0.2+ · PowerShell 5.1（系统自带）· 无第三方运行时依赖

![preview](docs/preview.png)

> 截图里是演示会话名，不是真实数据；这里是只展开 DSH 组时的样子，实际一次只展开鼠标所在的那一组。

## 特性

- **三组独立胶囊**：电量、设备、DSH 会话各自是独立窗口，可分别拖动，位置写入 `layout.json`。
- **按段展开**：右侧常驻一条三段细条（电量 / 设备 / DSH）；鼠标停在哪段只展开哪组，移开约 0.7 秒收回。
- **半透明胶囊**：没有整块卡片背景，每一行都是带细边框和轻阴影的胶囊，桌面/壁纸会透出来。
- **只显示在线设备**：蓝牙列表用 WinRT `BluetoothDevice.ConnectionStatus` 过滤，配对过但没连上的设备（包括连接记录）不会出现；2.4G 只显示当前插着的接收器。
- **DSH 跳转**：Host 通过 SSE 推送「打开某个会话」，网页端 Client 调 `uiWorkspace.openSession`。DSH 窗口在后台也能立即切换。
- **低开销**：硬件枚举走 SetupAPI，不走 `Get-PnpDeviceProperty`；刷新不会卡界面。
- **连接动画**：蓝牙 / 2.4G 设备新出现时，该行淡入并闪一下绿色光晕，右侧短暂显示「已连接」。
- **托盘常驻**：显示 / 收起、立即刷新、开机自启、退出。

## 安装

### 从本仓库安装

1. 把仓库放到任意本地目录（不要放在 `%USERPROFILE%\.dsh` 下）。
2. 打开 DSH → **Plugins** → **添加本地目录**，选择本目录。
   或者让 Agent 调用 `plugin_manager install_bundle`，`target` 指向本目录。
3. 安装完成后**刷新一次 DSH 页面**，让网页端的 Client 半边连上 SSE。
4. 插件会自动拉起桌面组件；也可以双击 [`widget/start.vbs`](widget/start.vbs) 手动启动。

卸载：在 **Plugins** 里移除 `dsh-system-hud`，再从托盘退出桌面组件。

### 只想看桌面组件

双击 `widget/start.vbs` 即可，不需要安装插件。此时 DSH 卡片会显示离线，因为没有 Host 写 `state.json`。

## 使用

- 鼠标移到右侧细条的上 / 中 / 下三段 → 只展开对应的电量 / 设备 / DSH 组；移开自动收起。
- 拖动胶囊标题（电量胶囊整条可拖）→ 移动该组，位置会自动保存。
- 双击胶囊标题 → 收起全部。
- 托盘图标左键 → 显示 / 收起上次那一组；右键 → 刷新、开机自启、退出。
- 点 DSH 会话胶囊 → 唤起 DSH 窗口并切换会话。

## 配置

运行时文件都在 `%USERPROFILE%\.dsh\system-hud\`：

| 文件 | 作用 |
| --- | --- |
| `state.json` | Host 每 2 秒写的会话 / 在线状态 |
| `layout.json` | 三组胶囊的位置；删掉可恢复默认位置 |
| `devices.json` | 2.4G 设备的品牌 / 型号覆盖表 |
| `open.json` | 组件写「要打开哪个会话」，Host 读走后删除 |
| `widget.alive` | 组件心跳，Host 用它判断是否需要重新拉起 |
| `widget.log` | 组件日志 |

`devices.json` 的键是 `VID-PID`（大写），值支持 `brand` 和 `model`：

```json
{
  "1D57-FA60": { "brand": "狼蛛", "model": "SC650" },
  "3243-0131": { "brand": "诺为", "model": "Wireless Presenter" }
}
```

> 键里的 `:` 也会被当作 `-` 处理，两种写法都行。

## 工作方式

```
DSH Host 插件 (index.js)
  ├─ session/event + api-session/*  → 维护会话列表
  ├─ sessionController.list()       → 定期校准标题 / 运行状态
  ├─ state.json                     → 桌面组件读
  ├─ open.json                      → 组件点击会话后写入
  └─ /x-system-hud/events (SSE)     → 推给网页端 Client

网页端 Client (client.js)
  └─ EventSource → ctx.get('uiWorkspace').openSession(id)

桌面组件 (widget/system-hud.ps1)
  ├─ WPF 多窗口 + 胶囊样式
  ├─ SetupAPI 枚举蓝牙 / USB 设备（蓝牙电量读 HFP AG 节点）
  ├─ WinRT BluetoothDevice.ConnectionStatus 过滤未连接设备
  ├─ Win32_Battery 读本机电量
  └─ 托盘图标、心跳、位置持久化
```

硬件枚举不经过 `Get-PnpDeviceProperty`，因为它在这个场景里一次要几秒；直接调 `SetupDiGetDeviceProperty` 是毫秒级。

蓝牙电量通常不在 `BTHENUM\DEV_*` 这个「设备」节点上，而在 `Hands-Free AG` 节点（`BTHENUM\{0000111E-...}`）的 `DEVPKEY_Bluetooth_Battery` 里。组件会遍历所有 PnP 节点，按 MAC 合并电量。

## 已知限制

1. **蓝牙电量取决于设备是否向 Windows 上报。**
   很多耳机把电量写在 Hands-Free AG 设备节点上，本项目会遍历所有 PnP 节点并按 MAC 合并；完全不暴露该属性的设备才显示「未上报」。
2. **2.4G 电量没有通用标准。**
   鼠标/键盘的 2.4G 接收器通常只走厂商私有 HID 协议；没有协议时显示「未上报」。本项目的示例设备（狼蛛 SC650，VID/PID `1D57:FA60`）就属于这种情况。
3. **细条固定在主屏右侧且始终置顶**，可能压住其他软件右边缘 16px。
4. **仅支持 Windows**；组件依赖 PowerShell 5.1 和 WPF。
5. 第一次装插件后要刷新一次 DSH 页面，Client 半边才会加载。

## 隐私

- 所有数据都只在本机流转：设备枚举、`state.json`、`open.json` 都在本机。
- 插件只注册本地 DSH Web 路由（`/x-system-hud/*`），不连接外部网络，也没有遥测。
- 点会话时调用 `dsh://open` 唤起 DSH 窗口。

## 开发

```text
dsh-system-hud/
├─ index.js              Host 插件：会话状态、SSE、拉起组件
├─ client.js             网页端 Client：EventSource → openSession
├─ cordis.patch.yml      Bundle 插入行
├─ package.json
├─ icon.svg
├─ locale/{zh,en}.json
├─ widget/
│  ├─ system-hud.ps1     WPF 桌面组件
│  └─ start.vbs          无窗口启动器
└─ docs/preview.png
```

- 单独调试组件：双击 `widget/start.vbs`，日志在 `%USERPROFILE%\.dsh\system-hud\widget.log`。
- 改 Host / Client 后需要重新加载插件（或在 Plugins 里关开一次），Client 改动还需刷新 DSH 页面。
- 语法检查：`node --check index.js`、`node --check client.js`。

## License

[MIT](LICENSE)
