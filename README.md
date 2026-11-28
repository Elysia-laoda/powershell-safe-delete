# SafeDelete

删除走回收站，并拒绝那些几乎必定是误操作的删除目标。

English: [README.en.md](README.en.md)

`Remove-Item` 是**永久删除**：它从不使用回收站，加不加 `-Force` 都一样。本模块提供三个函数，把删除变成可撤销的操作，并在删除前后各做一次核对。

## 安装与导入

```powershell
Import-Module .\SafeDelete\SafeDelete.psd1
```

或把 `SafeDelete\` 放进 `$env:PSModulePath` 的任一目录后 `Import-Module SafeDelete`。支持 Windows PowerShell 5.1 与 PowerShell 7。

## 用法

```powershell
# 删除：默认走回收站
Remove-Safely .\build
Remove-Safely .\a.log, .\b.log
Get-ChildItem .\temp | Remove-Safely

# 预演：只打印将要发生的操作，不动文件
Remove-Safely .\build -WhatIf

# 查询：原路径 + 删除时间，最新在前
Get-RecycledItem
Get-RecycledItem -Path D:\work

# 还原
Get-RecycledItem -Path D:\work | Restore-RecycledItem
Restore-RecycledItem -Path D:\work\notes.txt
```

只把 `rm` 别名指向 `Remove-Safely` 时要注意参数不同：`Remove-Safely` 没有 `-Recurse`（目录默认递归），`-Force` 的含义也不同（它是护栏的解除开关，不是"强制删除只读项"）。

## 护栏

下列目标在**不带 `-Force`** 时会被拒绝，并说明拒绝理由：

| 目标 | 为什么危险 |
|---|---|
| 卷根（`D:\`、`E:\`） | 删掉整卷内容，且这种命令几乎总是拼错路径的结果 |
| 卷的顶层目录（`D:\proj`） | 数据盘上的顶层目录通常就是项目根 |
| 路径中含 `..` | 未规范化的路径，解析结果依赖上下文 |
| UNC／网络路径 | 那里没有回收站，删除会变成永久的 |
| 超过 `-MaxItemsWithoutForce`（默认 1000）的目录树 | 数量级提示，让人先停下来看一眼 |

`-Force` 解除以上全部限制；`-AllowTopLevel`、`-AllowNetwork` 可只解除其中一项。`-Permanent` 是显式退出通道，走 `Remove-Item` 永久删除。

删除**之后**还会回查回收站：如果目标已从磁盘消失却没有出现在回收站里（该卷没有回收站、或条目超过回收站容量上限），会发出警告 —— 请求了"可撤销"却得到"不可撤销"，是必须被说出来的失败。

## 实测结论

以下每一条都在 Windows 本机以 Windows PowerShell 5.1.26100 与 PowerShell 7.6.6 双引擎实测：

1. **`Remove-Item` 从不使用回收站。** 普通、`-Force`、`-Recurse -Force`、只读项四种写法一条都没进回收站；作为正对照，`Microsoft.VisualBasic.FileIO.FileSystem::DeleteFile(..., SendToRecycleBin)` 确实进了。所以"`-Force` 绕过了回收站"是一个错误的归因。
2. **`-Force` 的实际作用是删掉只读／隐藏项并压制确认提示。** 反向实测：目录里含只读文件时，不带 `-Force` 的删除会报"访问权限不足"，只读文件与目录**幸存**。
3. **去掉 `-Force` 并不能防止误删。** 只含普通文件的目录树用 `Remove-Item -Recurse`（不带 `-Force`）**静默全删，不弹任何提示**。
4. **回收站条目的显示名会隐藏扩展名。** `plain.txt` 在回收站里叫 `plain`，扩展名由 `System.FileExtension` 单独给出（`.txt`），而 `System.Recycle.DeletedFrom` 只给所在目录。三者合起来才能还原出原始完整路径 —— 只按名字拼会丢掉扩展名。
5. **`System.Recycle.DateDeleted` 返回的是 UTC。** 代码里做过换算与自检（删除时间不可能在未来），两种时区约定都能自纠。
6. **还原不依赖本地化动词名。** 中文 Windows 上回收站动词是 `还原(&E)`，而流传较广的 `InvokeVerb('ESTORE')` 与 `InvokeVerb('Restore')` **都不生效**。还原改为按回收站内部结构操作：把 `$R` 数据项移回原路径，再删除 `$I` 元数据文件（这正是外壳自己还原时做的事），文件与目录都适用，且不留幽灵条目。
7. **不要调用不带参数的 `InvokeVerb()`。** 它会走"默认动词"并弹出模态对话框；实测在非交互环境里**把进程挂死**（需要强制结束）。

作为**补充**手段（不能替代本模块，因为删除仍然是永久的）：

```powershell
$PSDefaultParameterValues['Remove-Item:Confirm'] = $true
```

它让每次 `Remove-Item` 先确认，**`-Force` 也绕不过**，唯一的绕过口是显式写 `-Confirm:$false`。代价是所有加载该 profile 的非交互删除都会失败（fail-closed）—— 安全，但会打断无人值守脚本。

## 局限

- 仅 Windows。
- 目标卷必须有回收站；没有时外壳会永久删除（模块会告警）。
- 条目超过回收站容量上限时同样会被永久删除（模块会告警）。
- 回收站按卷、按用户 SID 隔离：其他用户或其他机器删掉的条目无法由此还原。
- 还原依赖回收站自 Vista 以来稳定的 `$R`／`$I` 布局；布局不符时函数报错，不会静默当作成功。

## 测试

```powershell
powershell -NoProfile -File .\tests\Test-SafeDelete.ps1
```

- 前置条件：`E:\_safedelete-test\run` 不存在（存在则中止，而不是复用一个来源不明的目录）。
- 全部活动都在 `E:\_safedelete-test\run` 内，该目录之外的任何东西都不是删除目标。
- 护栏用例一律带 `-WhatIf`：即使某条护栏失效，也不会有东西被删掉。
- 测试会在回收站里留下条目，这是它收集的证据，不是残留。

## 许可

MIT，见 `LICENSE`。
