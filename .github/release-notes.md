## English

<!-- Summarize the changes in this release here. -->

Eligo {{VERSION}} runs on Apple Silicon and Intel Macs with macOS 15 or later. [Installation guide](https://github.com/xwaynedx/Eligo/blob/v{{VERSION}}/README.md#install) · [Full changelog](https://github.com/xwaynedx/Eligo/blob/v{{VERSION}}/CHANGELOG.md)

<details>
<summary>Download, installation and upgrade instructions</summary>

### Download and Verify

> **Safari users**
>
> Before downloading, go to Safari → Settings → General and turn off **Open “safe” files after downloading** to keep the original ZIP for verification. If Safari asks for permission to download from GitHub, click **Allow**. You can restore the setting once both files have downloaded.

Download both files from **Assets** below and save them in the same folder.

- `Eligo-{{VERSION}}-macos-universal.zip`
- `Eligo-{{VERSION}}-macos-universal.zip.sha256`

Open Terminal in that folder and run the following command. Continue only when the file name is followed by `OK`.

```sh
shasum -a 256 -c Eligo-{{VERSION}}-macos-universal.zip.sha256
```

### First Installation

Eligo is ad-hoc signed and has not been notarized by Apple. Only approve a download you trust and have verified.

1. Open the ZIP in Finder. Drag **Eligo** into **Applications** and open it there. If you open it directly from **Downloads**, macOS may use a temporary path.
2. If you see **“Eligo” Not Opened** and Apple says it could not verify that Eligo is free of malware, click **Done**. If Eligo opens, skip to step 4.
3. In **System Settings → Privacy & Security**, find Eligo and click **Open Anyway**. Confirm in the next dialog and authenticate if prompted.
4. In the menu bar, click the Eligo icon and choose **About Eligo**. Confirm the version is `{{VERSION}}`.

Use the Welcome Guide to set Eligo as your default browser. On the last screen, automatic checks are preselected if you have never chosen. Finish to save your choice, or skip to keep your current setting. You can change it in **Settings → General**.

### Upgrading

1. After verifying the ZIP, finish any deferred links you want to keep, then choose **Quit** from the Eligo menu.
2. Open the ZIP in Finder. Drag **Eligo** into **Applications** and choose **Replace**.
3. Reopen Eligo from **Applications**. If the verification alert appears again, follow steps 2–3 under First Installation.
4. Open **About Eligo** from the menu bar and confirm the version is `{{VERSION}}`.

Upgrading leaves your automatic check setting unchanged.

</details>

## 简体中文

<!-- 在这里概述本次更新。 -->

Eligo {{VERSION}} 支持运行 macOS 15 或更新版本的 Apple 芯片和 Intel Mac。[安装指南](https://github.com/xwaynedx/Eligo/blob/v{{VERSION}}/README.zh-CN.md#安装) · [完整更新日志](https://github.com/xwaynedx/Eligo/blob/v{{VERSION}}/CHANGELOG.zh-CN.md)

<details>
<summary>下载、安装与升级说明</summary>

### 下载与校验

> **Safari 用户**
>
> 下载前，请在 Safari 浏览器的“设置 → 通用”中取消勾选「下载后打开“安全的”文件」，以保留用于校验的原始 ZIP 文件。如果 Safari 询问是否允许从 GitHub 下载文件，请点“允许”。两个文件下载完成后，可恢复原设置。

在下方的 **Assets** 中下载以下两个文件，放在同一个文件夹中。

- `Eligo-{{VERSION}}-macos-universal.zip`
- `Eligo-{{VERSION}}-macos-universal.zip.sha256`

在该文件夹中打开终端，运行以下命令。看到文件名后显示 `OK` 再继续。

```sh
shasum -a 256 -c Eligo-{{VERSION}}-macos-universal.zip.sha256
```

### 首次安装

Eligo 使用 Ad-hoc 签名，未经 Apple 公证。请先确认下载来源可信且 ZIP 校验通过，再放行。

1. 在访达中打开 ZIP 包，把解压得到的 Eligo 拖进“应用程序”，再从那里打开。直接从“下载”打开时，macOS 可能会使用临时路径。
2. 如果看到「未打开“Eligo”」，提示 Apple 无法验证 Eligo 是否包含恶意软件，点“完成”。如果 Eligo 已打开，跳到第 4 步。
3. 打开“系统设置 → 隐私与安全性”，找到 Eligo，点“仍要打开”。在「打开“Eligo”？」确认框中再次点“仍要打开”，按提示验证身份。
4. 点菜单栏中的 Eligo 图标，选择“关于 Eligo”，确认版本号为 `{{VERSION}}`。

在欢迎引导中将 Eligo 设为默认浏览器。如果从未做过选择，最后一步会预先勾选“自动检查更新”。完成引导会保存选择，跳过则保留原设置。随时可在“设置 → 通用”中修改。

### 覆盖升级

1. 校验 ZIP 后，先处理需要保留的挂起链接，再从 Eligo 菜单选择“退出”。
2. 在访达中打开 ZIP 包，把 Eligo 拖进“应用程序”，选择“替换”。
3. 从“应用程序”重新打开 Eligo。如果再次出现验证提示，按“首次安装”的第 2–3 步放行。
4. 从菜单栏打开“关于 Eligo”，确认版本号为 `{{VERSION}}`。

升级不会改变原有的自动检查设置。

</details>
