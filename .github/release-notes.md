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

Eligo is currently ad-hoc signed and has not been notarized by Apple.

1. Open the ZIP, drag the extracted Eligo into Applications, and open it from there.
2. If macOS says Apple cannot check Eligo for malicious software, choose **Done**. Do not choose **Move to Trash**.
3. Open System Settings → Privacy & Security, find Eligo, choose **Open Anyway**, confirm in the follow-up dialog, and authenticate when macOS asks.
4. Open About Eligo from the menu bar and confirm the version is `{{VERSION}}`.

### Upgrading

1. Quit Eligo from the menu bar.
2. Replace the old Eligo in Applications with the newly downloaded and extracted Eligo.
3. Reopen Eligo. If macOS blocks it, follow steps 2–3 under First Installation.
4. Open About Eligo and confirm the version is `{{VERSION}}`.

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

当前版本使用 Ad-hoc 签名，未经 Apple 公证。

1. 打开 ZIP 包，把解压得到的 Eligo 拖进“应用程序”，从那里打开 Eligo。
2. 如果 macOS 提示无法打开 Eligo，因为 Apple 无法检查其是否包含恶意软件，选择“完成”，不要选择“移到废纸篓”。
3. 打开“系统设置 → 隐私与安全性”，找到 Eligo，点“仍要打开”，在后续确认框中继续放行，并按系统提示验证身份。
4. 从菜单栏打开“关于 Eligo”，确认版本号为 `{{VERSION}}`。

### 覆盖升级

1. 从菜单栏退出 Eligo。
2. 用新下载并解压得到的 Eligo 替换“应用程序”里的旧版本。
3. 重新打开 Eligo。如果 macOS 提示无法打开，请按“首次安装”的第 2–3 步放行。
4. 打开“关于 Eligo”窗口，确认版本号为 `{{VERSION}}`。

</details>
