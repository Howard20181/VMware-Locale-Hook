# VMware Workstation Pro 26H2 免注入简体中文包

这个包直接使用 VMware 原生的 `messages\zh_CN\vmware.vmsg` 与 `pref.locale` 机制，不安装 Hook、不注入进程、不修改 `vmware.exe`。

适用版本：VMware Workstation Pro 26H2（26.5.0 build 25993741），Windows x64。

## 包含内容

```text
messages\zh_CN\vmware.vmsg   由本仓库 zh_CN 语言包（v2.1.0）构建的 26H2 消息目录，6939 条
install.ps1 / install.cmd    复制语言文件并写入 pref.locale = "zh_CN"
uninstall.ps1 / uninstall.cmd 删除语言文件并还原安装前的 pref.locale 与已有 zh_CN 目录
manifest.json                版本、条数与 vmg SHA-256
```

## 安装

1. 完全关闭 VMware Workstation（包括托盘图标和正在运行的虚拟机）。
2. 解压本包。
3. 双击 `install.cmd`，在 UAC 提示中允许管理员权限。
4. 直接使用**原版 VMware Workstation 快捷方式**启动即可。

安装脚本会：

- 校验 `vmware.vmsg` 的 SHA-256 与目标 VMware 版本；
- 备份安装前已有的 `messages\zh_CN`（如果有）与 `preferences.ini` 到 `%LOCALAPPDATA%\VMLH-Direct\backup`；
- 将 `vmware.vmsg` 复制到 `<VMware 安装目录>\messages\zh_CN\`；
- 在 `%APPDATA%\VMware\preferences.ini` 中设置 `pref.locale = "zh_CN"`，保持原文件编码。

如果 VMware 正在运行，脚本会停止并提示先关闭，不会强行关闭正在运行的虚拟机。

## 还原

关闭 VMware 后双击 `uninstall.cmd`。脚本会校验当前 `vmware.vmsg` 仍由本包安装，然后恢复安装前的 `messages\zh_CN` 状态和 `pref.locale`。

## 覆盖范围与限制

- 消息目录由本仓库的 `zh_CN` v2.1.0 语言包构建，覆盖从 26H2 二进制提取的全部 **6868 / 6868** 条非空英文 key（目录共 6939 条，其余 71 条为旧版本保留条目）。
- **没有 Hook 就不能使用运行时文本桥、字体替换和布局修复**。`packs\zh_CN\strings\ui-resources.jsonl` 中的 184 条旧式 UI 资源文本（以及 `vmui-zh_CN.dll` / `vmappsdk-zh_CN.dll` 中的对话框/菜单/字符串）不在 `vmware.vmsg` 内，部分二级对话框、旧式控件或系统自绘文本可能仍显示英文。
- 本包不包含 `vmui-zh_CN.dll`、`vmappsdk-zh_CN.dll`、`vmware-tray.exe` 或 `vmnetcfg.exe` 的资源汉化，也不包含 Hook 版的字体回退、控件布局修复和 `vmnetcfg` 文本桥。
- 若需要最完整的主界面、二级对话框与字体布局修复，应使用仓库的 Hook 版本；本包面向只想“放一个文件 + 改一行配置”的场景。
- VMware 升级可能重置 `messages` 下新增的目录，升级后需要重新安装本包。
