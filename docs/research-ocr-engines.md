# OCR 方案调研：Vision 冷启动、商业 OCR、开源 OCR

调研时间：2026-11-27（同一天根据更深入的测试改过第 1–3 节）。测试电脑：macOS 27.0.1，Apple Silicon。
免费额度和价格经常变，下面的数字都是当天查到的，接入前以各家控制台为准。

## 0. 2026-12-31 更新：改为先用「实况文本」（`ImageAnalyzer`），Vision 留作备用

起因是截图识字认不出竖排的日文和中文（[#40](https://github.com/XueshiQiao/qduo/issues/40)）。
下面第 1–6 节是 11 月写的，讲的是 Vision 的 `VNRecognizeTextRequest`，它现在只在「实况文本」没认出来时才用。

**现在的做法**（代码在 `Sources/PopBar/Capture/` 的 `RecognitionChain.swift`、`LiveTextReader.swift`、`VisionTextReader.swift`）：

```
先用 ImageAnalyzer 识别
如果 认出了文字：直接用这个结果
否则（报错、超过 10 秒没结果、没有认出文字）：改用 VNRecognizeTextRequest 再识别一次
```

**「预览」用的是什么**（macOS 27.0.1 上查的）：「预览」直接调用系统内部的 `VKCImageAnalyzer`，识别在系统后台服务
`mediaanalysisd` 里进行，系统日志里写着客户端是 `com.apple.Preview`。公开的 `ImageAnalyzer` 底下调用的是同一个类的同一个方法。
`VNRecognizeTextRequest` 不经过这个服务，在 App 自己的进程里识别，所以才有第 2 节说的编译等待。

**错字率对比**（程序生成的图片，每组 3 种字号、深色和浅色背景）：

| 图片类型 | `VNRecognizeTextRequest` | `ImageAnalyzer` |
|---|---|---|
| 竖排日文 | 90.5%–93.9% | 0.5%–3.6% |
| 竖排中文（简体、繁体） | 90.8%–94.2% | 0%–16.7%（主要错在 15 像素的小字） |
| 横排中、英、日、韩、代码 | 0%–1.6% | 0%–1.4% |
| 横排，中英文混在同一行 | 22.0% | 21.7% |

在一个没运行过的程序里，`ImageAnalyzer` 第一次识别用了 0.27 秒。

**`ImageAnalyzer` 的缺点**：它只返回文字，不返回位置，所以下面这些 QDuo 没办法自己纠正。

- 竖排文字旁边还有横排文字时，24 种排版里有 9 种列序反了，主要是只有两列的情况；只有竖排文字时 24 种全对。
- 表格变成一格一行。一段话折成好几行时，会接回成一整段。
- macOS 13 到 26 上能不能认竖排，还没有测过。

**11 月的调研为什么漏了它**：10 月 29 日测过一次，但测试程序用信号量让主线程停在那里等结果，`ImageAnalyzer` 在这种情况下不会返回，
卡了 9 分钟后被停掉，没有数据。这件事没有写进提交说明和本文档，11 月 27 日上网也没搜到别人的测试结果，就没有补测。
以后某个方案「没测成」，也要写进文档。写命令行测试程序时，用 `dispatchMain()` 让主线程保持运转。

## 1. 背景：Vision 的「识别模型版本」是什么

QDuo 的截图识别（Screenshot Text）用的是 Apple 系统自带的 Vision 框架，代码在
`Sources/PopBar/Capture/TextRecognizer.swift`。识别文字时创建一个 `VNRecognizeTextRequest`
（「识别文字请求」），交给 Vision 执行。

同一个 `VNRecognizeTextRequest` 背后，Apple 换过几代识别引擎，每一代叫一个 **revision**（修订版本）。
写代码时可以用 `request.revision = 2` 指定用哪一代；不写就用最新的那一代。QDuo 没写，所以用的是 revision 3。

| 版本 | 哪一年、哪个系统开始有 | 支持的语言（accurate 模式） | Apple 的态度 |
|---|---|---|---|
| revision 1 | 2019 年，macOS 10.15 | 只有英文 | macOS 15 起不推荐使用（deprecated） |
| revision 2 | 2020 年，macOS 11 | 英、法、意、德、西、葡、简体中文、繁体中文，共 8 种 | **macOS 15 起不推荐使用（deprecated）**，官方让改用 revision 3 |
| revision 3 | 2022 年，macOS 13 | 再加上日、韩、俄、泰、越南、阿拉伯文、粤语等，共 33 种；还改进了旋转文字和手写；只有它支持「自动识别语言」 | 当前版本 |

「Apple 的态度」一列来自 Xcode SDK 里的 `Vision.framework/Headers/VNRecognizeTextRequest.h`。
语言列表是在这台电脑上用 `supportedRecognitionLanguages()` 读出来的。

几个相关的设置：

- `recognitionLevel`：`.accurate`（准确）或 `.fast`（快速）。`.fast` 不支持中文，所以中文只能用 `.accurate`。
- `recognitionLanguages`：要识别的语言列表。**实测只有排在第一位的语言会起作用**（见 2.4）。
- `automaticallyDetectsLanguage`：自动识别语言，只有 revision 3 有。QDuo 现在打开了这个设置。
- macOS 15 起还有一个新写法 `RecognizeTextRequest`。之前在 QDuo 里测过，它第一次识别和旧写法一样慢
  （见 `TextRecognizer.swift` 顶部的注释）。

## 2. Vision 为什么会慢：调查结果

### 2.1 慢在哪一步

慢只发生在第一次：系统要先把识别模型编译成这台电脑的神经网络引擎（Apple Neural Engine）能跑的格式。
编译好之后，同样的识别只要约 0.05 秒。

在冷启动的 12 秒里用 `sample` 抓了测试程序的调用栈：程序自己什么也没做，一直停在 Vision 内部
TextRecognition 框架里的 `semaphore_wait_trap`（等待）上。这段时间 CPU 占用最高的是系统服务
**ANECompilerService**（神经网络引擎的模型编译服务）。把识别设成只用 CPU（`setComputeDevice`）、
只用 GPU 或只用神经网络引擎，冷启动都是 11.7–12.1 秒，说明这个设置绕不开编译。别的开发者也遇到了同样的情况
（[cuttle-ai #66](https://github.com/lennystepn-hue/cuttle-ai-screen-recorder/pull/66)）。

### 2.2 编译结果存在哪里、什么时候会失效

编译结果存在 App 自己的缓存目录里：

```
~/Library/Caches/<App 的 bundle id>/com.apple.e5rt.e5bundlecache/<macOS 的 build 号，比如 26A434>/<模型的哈希>/…bundle
```

每个模型编译出来只有几十 KB。实测（同一个测试程序）：

```
同一个程序，开一个新进程再识别                -> 0.17 秒（缓存还在）
同一个名字的程序，重新编译成新版本再识别      -> 0.2 秒（缓存还能用）
换一个名字的程序                              -> 12 秒（缓存目录按名字分，对 App 来说就是按 bundle id 分）
把缓存目录挪走之后再识别                      -> 11.7 秒（重新编译）
```

所以下面这些情况会让编译重新来一遍：

- App 第一次在这台电脑上运行；正式版和 Debug 版的 bundle id 不同，各编译各的。
- macOS 更新：缓存目录按 macOS 的 build 号分，换了系统版本就是一个新的空目录。
- 缓存目录被删掉：磁盘空间不够时系统会清理 `~/Library/Caches`，清理软件也会删。
- 不确定的情况：QDuo 正式版在 2026-11-15 升级到 v26.11.27 时，缓存里的模型被重新生成了（日志里那次预热用了 16.8 秒）。
  但测试程序重新编译、名字不变时缓存还能用。另一个项目测到「名字不变、但代码签名的 identifier 变了」也会失效
  （[stc-screen-capture #462](https://github.com/patcartelli/stc-screen-capture/pull/462)）。
  QDuo 那次具体是哪个原因没查清。

把 QDuo 缓存目录里每一项的创建时间和日志里慢的那几次对了一下，全部对得上：
Debug 版 10-02 22:17、11-01 16:08、11-02 17:04；正式版 10-08 23:16、11-15 12:11。

**这也解释了 24 小时测试里那一次：** 一个已经热好的程序后来又要重新编译 12 秒，最可能的原因是缓存文件在中途被删掉了。
那次之前还有一次对有字的图片 8 毫秒就返回空结果。有人报告过，缓存目录里只剩空文件时，Vision 会把它当成已经编译好的模型去加载，
然后直接失败（[vorssaint-utils #3844](https://github.com/vorssaint/vorssaint-utils/issues/3844)）。
两件事可能是同一个原因，但没有证实。

### 2.3 是 revision 3 的问题，还是 macOS 27 的问题

更准确地说，慢的是**某几个模型在 macOS 27 上的第一次编译**，跟 revision 几没有直接关系。
每次都用一个从没识别过的新程序，测第一次识别的耗时：

| 设置 | 第一次识别（冷启动） | 说明 |
|---|---|---|
| revision 3，中文优先 | 11.8 秒 | 编译中文模型（中文、日文假名、英文都能认） |
| revision 3，只有英文或英文优先 | 22.7–23.0 秒 | 编译英文（拉丁字母）模型，比中文还慢一倍 |
| revision 3，自动识别语言（QDuo 现在） | 11.8 秒起 | 先编译中文模型；碰到纯英文的内容时，可能还要再编译英文模型 |
| revision 3，中文模型编译好之后再切到自动识别、日文、韩文 | 0.09–0.15 秒 | 这几种和中文共用模型 |
| revision 2，中文优先 | 0.9 秒 | 只有这一种冷启动快，原因不明 |
| revision 2，英文优先 | 11.8 秒 | revision 2 的英文模型一样慢 |

「先编译中文、碰到英文再编译一次」也解释了 `TextRecognizer.swift` 注释里记下的现象：用真实截图冷启动时，
第一次识别 12–14 秒，第二次又要 12–13 秒。现在的预热图片「Hello 你好 12345」一次就把两个模型都编译了（23–27 秒）。

macOS 27 在这件事里起了什么作用：

- 「第一次用时编译模型并缓存」是 Apple 一直有的机制。Core ML 也一样：Apple 的技术支持在论坛上说，
  App 更新后第一次加载模型要重新编译，建议在后台预热（[Apple 论坛 853157](https://developer.apple.com/forums/thread/853157)）。
- 但**十几到几十秒的冷启动，以及编译之后识别返回空结果、报 `E5RT … Code: 13`、卡住不返回，目前查到的报告全部来自 macOS 27**
  （27.0、27.0.1、27.2）。macshot 的报告者说，同样的程序在 macOS 26 和 15 上从没卡过
  （[macshot #439](https://github.com/sw33tLie/macshot/issues/439)）。
  其他报告：[macshot #482](https://github.com/sw33tLie/macshot/issues/482)、[Easydict #1376](https://github.com/tisfeng/Easydict/issues/1376)、
  [TRex #95](https://github.com/amebalabs/TRex/pull/95)。缓存目录名里的 `26A434` 就是 macOS 27.0.1 的 build 号。
- 这台电脑 2026-09-17 升级到 macOS 27.0，QDuo 的截图识别 2026-09-24 才有，所以本机没有 macOS 26 上的数据。
  要彻底确认，得在一台 macOS 26 的真机上跑同样的测试程序。虚拟机不行：虚拟机里没有神经网络引擎，Vision 会直接用 CPU，不需要编译。

为什么新版本反而更慢：revision 3 支持的语言多了很多，还加了手写和旋转文字识别，模型更大，编译更久。
编译好之后两个版本一样快（约 0.05 秒），慢的只是这一次性的编译。至于 revision 2 的中文模型为什么只要 0.9 秒，
从外面看不出来，可能是它比较小，也可能是系统里已经有编译好的版本。这一点是猜测。

### 2.4 revision 2 靠不靠谱：准确率对比

用 14 张带标准答案的生成图片测了一遍。图片包括：中英混排、纯英文、代码、繁体中文、日文、韩文，
字号 13–26 像素，有深色背景也有浅色背景。

| 设置 | 字符错误率 | 主要问题 |
|---|---|---|
| revision 3 + 自动识别语言（QDuo 现在） | **0.8%** | 基本没错 |
| revision 3 + 中文优先 | 5.4% | 英文里的括号变成全角「（）」；代码里的 `let`、`client` 被认成 `Let`、`cLient`；韩文认不出 |
| revision 2 + 中文优先 | 5.4% | **14 个例子的输出和上一行一字不差**，连错的地方都一样 |
| revision 2 + 英文优先 | 42.1% | 中文全变成乱码 |

用仓库 `screenshots/` 里的两张真实截图对比：revision 2 多认出不少乱码，比如把图标认成「③ 关」「え」「口」；
revision 3 + 中文优先最干净，但同样有全角括号的问题；revision 3 + 自动识别语言偶尔会把装饰图案认成越南文。

结论：

- revision 2 的中文识别结果和 revision 3 中文优先时一样，并不更差；但在真实截图上更容易把图标认成字。
- revision 2 没有自动识别语言，只能二选一：中文优先时英文会出全角符号和大小写错误；英文优先时中文全丢。
- revision 2 从 macOS 15 起被 Apple 标为不推荐使用，以后的系统可能把它去掉。
- 所以**上一版文档里「中英文默认改用 revision 2」的建议撤回**。
- 另一个项目报告：macOS 27 上 revision 3 打开自动识别语言时，中英混排会被认成乱码，14 个例子只对 3 个
  （[macos27-vision-ocr-bug](https://github.com/missuo/macos27-vision-ocr-bug)）。在这台电脑的 14 个例子上**没有复现**，
  自动识别语言反而是最准的。

### 2.5 编译缓存在 App 运行时被删掉会怎样（2026-11-27 实测）

```
21:38:24  删掉一个正在运行的测试程序的编译缓存目录
21:38:26 → 21:38:38  这个程序每 3 秒识别一次，连续 5 次都在 5–13 毫秒内报错：
          e5rtError("e5rt_execution_stream_operation_create_precompiled_compute_operation_with_options call failed", 13)
          15 秒内没有自己恢复，也不会重新编译
21:38:39  启动同一个程序文件的一个新进程，识别一次
21:38:41  原来的进程恢复正常（新进程才开始编译 2 秒）
21:39:07  新进程编译完成（27.7 秒），缓存目录重建
```

把删掉的目录原样放回去，原来的进程也会马上恢复。在 QDuo 的 Debug 版里用同样的方法测了一遍，结果一样。

这很可能就是 macOS 27 上「识别一直返回空、报 E5RT Code 13、只有重启才能好」的原因，也能解释 24 小时测试里那次 8 毫秒返回空。
QDuo 原来「结果为空就在同一个进程里再试一次」的做法修不好这种情况，要另起一个新进程识别一次
（见 `docs/ocr-cache-monitor-plan.md` 第 0 节）。

另外：预热图片原来是一行「Hello 你好 12345」，在 macOS 27 上「你好」会被认成数字，但 3 个模型照样都编译了，所以预热本身有效。
中英混在一行时被认错这件事，对真实截图也可能有影响，值得以后单独看。

### 2.6 47.5 小时实测（2026-11-27 → 11-29）

真实使用环境下，编译缓存一次都没有被系统自己清掉；代码签名不同的同名程序会让缓存重新编译。
详细结果和最终上线方式见 `docs/ocr-cache-monitor-plan.md` 开头的「结果和上线方式」。

## 3. 冷启动怎么处理（建议）

（这一节说的是 Vision，它现在是备用的，见第 0 节。）

前提：继续用 revision 3 + 自动识别语言，准确率最好，也是 Apple 当前支持的版本。

「每半小时自动识别一次」**挡不住缓存失效**。缓存是磁盘上的文件，失效是因为文件被删掉、或者 macOS 换了版本，
跟有没有经常使用无关。它只能在缓存被删掉之后，抢在用户之前把编译做完。既然知道了缓存在哪里，
可以直接检查缓存还在不在，比定时识别更准：

```
App 启动时、电脑从睡眠中唤醒后、Screenshot Text 打开期间每 10 分钟：
    检查 ~/Library/Caches/<bundle id>/com.apple.e5rt.e5bundlecache/<当前 macOS build 号>/ 里有没有编译好的模型文件
    如果 目录不存在，或者里面的 .bundle 是空的：
        在后台跑一次预热（识别内置的「Hello 你好 12345」图片，把中文和英文两个模型都编译好）
        日志里记一条「编译缓存不见了，重新预热」，并记下花了多久
    否则：
        什么都不做（只看了一下文件，几乎没有开销）

如果 检查不到这个目录结构（以后的 macOS 改了存放位置）：
    退回到每 30 分钟识别一次内置图片；花了超过 1 秒就记一条日志

用户截图识别时：
    如果 后台正在预热：显示「正在准备识别…」（现在已经有）
    如果 等了 10 秒还没结果：先显示「识别引擎还在准备」，不要让用户以为卡死了
```

注意：缓存目录的结构不是 Apple 公开的接口，以后可能会变，所以要有上面那条退路。

更彻底的办法是把 OCR 放进单独的辅助进程（XPC 服务）。不同进程之间不会互相卡：一个进程在编译时，
另一个已经热好的进程识别只要 0.17 秒。辅助进程卡死了也能直接杀掉重启，这一点在主进程里做不到。
但辅助进程有自己的缓存目录，也要单独编译一次，而且工作量大。等日志显示真的经常卡死再做。

另一条路是让 QDuo 不只依赖 Vision：接入云端 OCR 或本地 PP-OCRv5（见第 4–6 节）。在 Vision 还没准备好的时候，
可以用另一个引擎先顶上。

## 4. 商业 OCR

| 服务 | 接口 | 免费额度 | 怎么调用 | 免费额度用完之后 |
|---|---|---|---|---|
| 百度智能云 | 通用文字识别（高精度版）`accurate_basic` | 个人实名认证 1000 次/月，企业认证 2000 次/月；调用失败也算次数；用不完不留到下个月 | 控制台建应用拿到 API Key 和 Secret Key → 换 access_token（有效期 30 天）→ 图片转 base64，表单 POST 到 `aip.baidubce.com/rest/2.0/ocr/v1/accurate_basic`；结果在 `words_result[].words` | 要自己开通按量付费 |
| 腾讯云 | 通用印刷体识别 `GeneralBasicOCR`，高精度版 `GeneralAccurateOCR` | 每项服务 1000 次/月，每月 1 号发放，当月有效 | 用 SecretId 和 SecretKey 做 TC3-HMAC-SHA256 签名，POST 到 `ocr.tencentcloudapi.com`，请求头 `X-TC-Action: GeneralBasicOCR`，请求体放 `ImageBase64`；结果在 `TextDetections[].DetectedText` | **服务直接停掉，不会自动扣钱** |
| 阿里云 | `RecognizeGeneral`、`RecognizeAllText` | 每个接口 200 次/月 | 用 AccessKey 签名调用 2021-07-07 版本接口，请求体放图片二进制数据 | **自动转成按量付费**，用户可能被意外扣钱 |
| 火山引擎 | 通用文字识别 `OCRNormal` | 据说一共 5000 次，每秒最多 1 次；没查清是每月还是一次性 | AK/SK 签名调用视觉智能接口 | 第三方说 0.005 元/次，未核实 |
| Google Cloud Vision | `TEXT_DETECTION`、`DOCUMENT_TEXT_DETECTION` | 1000 次/月，之后每 1000 次 1.5 美元 | 只要一个 API Key，POST 到 `vision.googleapis.com/v1/images:annotate?key=…` | 必须绑信用卡；中国大陆连不上 |
| Azure AI Vision（Read） | Image Analysis 的 `features=read` | 免费档 5000 次/月，每分钟 20 次 | Endpoint 加 `Ocp-Apim-Subscription-Key` 请求头，同步调用 | 升级付费档 |
| OCR.space | 免费 OCR 接口 | 25000 次/月；每个 IP 每天 500 次；图片不超过 1 MB | 只要一个 apikey | 中文效果一般，不推荐 |
| 讯飞 | 通用文字识别 | 没查到可靠的免费额度 | — | — |

用大模型做 OCR：

- 智谱 GLM-OCR：模型 0.9B，API 很便宜（媒体报道约 0.2 元/百万 token），没查到免费额度。模型也开源了。
- 阿里云百炼 qwen-vl-ocr：新用户每个模型送约 100 万 token，90 天内有效。
- Gemini Flash-Lite：免费档额度各处说法差别很大（每天 1500 次到每天 20 次都有），以控制台为准。
- Mistral OCR：没有免费额度，每 1000 页 4 美元，主要面向整份文档。

大模型 OCR 的问题：每次要一两秒；偶尔会「改写」原文；QDuo 的 `LLMService` 现在只能发文字，要先加发图片的功能。

所有云端方案都会把用户的截图发出去，设置里要写清楚。网络往返大概几百毫秒到一两秒，没有实测。

## 5. 开源 OCR（只列效果好的）

| 方案 | 适合 QDuo 吗 | 说明 |
|---|---|---|
| PaddleOCR PP-OCRv5（用 ONNX Runtime 运行；RapidOCR 就是这样打包的） | 最合适 | 「先找文字区域、再识别文字」两步流程，中文效果是开源里最好的一档。mobile 版模型十几 MB，官方给的识别一步只要几毫秒，Apache-2.0。Mac 上可以用 ONNX Runtime 的 CoreML 后端，要多带约 30 MB 的库。没有现成的 Swift 封装，图片预处理、文字区域后处理、文字解码要自己写几百行，或者通过 FFI 调 Rust 库 `oar-ocr`。CoreML 后端会不会也遇到神经网络引擎的编译等待，要实测 |
| PaddleOCR-VL-1.6、GLM-OCR、MinerU2.5-Pro（0.9B–1.2B） | 截图取词用不上 | 文档解析评测 OmniDocBench 排最前（PaddleOCR-VL-1.6 约 96 分），但模型好几 GB，每张图几秒，适合整页 PDF 和表格 |
| dots.ocr、DeepSeek-OCR 2、olmOCR 2（3B–7B） | 不合适 | 要 GPU，慢 |
| Tesseract、EasyOCR | 不推荐 | 中文截图效果明显差 |

## 6. 怎么支持更多 OCR 方案

仿照 `Sources/Core/Speech/TTSEngine.swift`，加一个 `OCREngine` 协议：

```
OCREngine 协议：
    说明信息：id、显示名称、是不是本地运行、支持哪些语言、需不需要 Key
    recognize(截图) -> 识别出的每一行文字（附带位置，可选）

用户截图识别时：
    读出设置里选中的 OCR 引擎
    如果 选中的是云端引擎，并且钥匙串里有它的 Key：
        把截图发给云端，最多等 5 秒
        如果 成功：显示结果
        否则（超时、免费次数用完、没网）：改用 Vision 识别，并告诉用户为什么换了
    否则：
        用 Vision 识别（revision 3 + 自动识别语言）
```

建议的顺序：

1. 继续用 revision 3 + 自动识别语言，加上第 3 节的「检查编译缓存还在不在、不在就后台预热」。改动最小，不花钱。
2. 加腾讯云引擎（免费额度用完会停，不扣钱）；百度高精度版作为第二个选择。Key 存在现有的 `KeychainStore`。
3. 让 OCR 能用用户已经配好的大模型（qwen-vl-ocr、GLM-OCR、Gemini），前提是 `LLMService` 能发图片。
4. 最后考虑本地 PP-OCRv5：工作量最大，但得到一个离线、中文好、不受 macOS 版本影响的引擎。

## 参考链接

- [百度 OCR 免费测试资源](https://cloud.baidu.com/doc/OCR/s/fk3h7xu7h)
- [腾讯云 OCR 免费额度](https://cloud.tencent.com/document/product/866/35945)、[腾讯云 OCR 计费概述](https://cloud.tencent.com/document/product/866/17619)
- [阿里云 OCR 免费额度](https://help.aliyun.com/zh/ocr/product-overview/free-quota)、[阿里云 OCR 计费](https://help.aliyun.com/zh/ocr/product-overview/product-billing/)、[RecognizeAllText](https://help.aliyun.com/zh/ocr/developer-reference/api-ocr-api-2021-07-07-recognizealltext)
- [火山引擎免费服务表](https://www.volcengine.com/docs/86081/1660260)、[火山引擎 OCR](https://www.volcengine.com/product/OCR)
- [Google Cloud Vision 定价](https://cloud.google.com/vision/docs/pricing?hl=zh-tw)
- [Azure Vision 定价](https://azure.microsoft.com/en-us/pricing/details/computer-vision/)
- [OCR.space FAQ](https://ocr.space/faq)
- [GLM-OCR](https://github.com/zai-org/GLM-OCR)、[GLM-OCR 发布报道](https://www.aibase.com/zh/news/25178)
- [百炼 qwen-vl-ocr](https://help.aliyun.com/zh/model-studio/qwen-vl-ocr)、[百炼新用户免费额度](https://help.aliyun.com/zh/model-studio/new-free-quota)
- [Gemini 限额](https://ai.google.dev/gemini-api/docs/rate-limits)、[Mistral 定价](https://mistral.ai/pricing/api/)
- [PP-OCRv5 文档](https://github.com/PaddlePaddle/PaddleOCR/blob/main/docs/version3.x/algorithm/PP-OCRv5/PP-OCRv5.en.md)、[PP-OCRv5 ONNX 模型](https://huggingface.co/PaddlePaddle/PP-OCRv5_server_rec_onnx)、[oar-ocr](https://docs.rs/crate/oar-ocr/0.8.1/source/docs/models.md)、[RapidOCR 接入 PP-OCRv5](https://juejin.cn/post/7509702916456251442)
- [OCR 模型评测汇总](https://www.docsumo.com/blog/best-ocr-models)、[PaddleOCR-VL-1.5 论文](https://arxiv.org/pdf/2601.21957)
- [Easydict #1376](https://github.com/tisfeng/Easydict/issues/1376)、[macshot #439](https://github.com/sw33tLie/macshot/issues/439)
- 冷启动和编译缓存：[macshot #482](https://github.com/sw33tLie/macshot/issues/482)、[stc-screen-capture #462](https://github.com/patcartelli/stc-screen-capture/pull/462)、[cuttle-ai #66](https://github.com/lennystepn-hue/cuttle-ai-screen-recorder/pull/66)、[vorssaint-utils #3844](https://github.com/vorssaint/vorssaint-utils/issues/3844)、[TRex #95](https://github.com/amebalabs/TRex/pull/95)、[Apple 论坛 853157](https://developer.apple.com/forums/thread/853157)
- macOS 27 中英混排乱码：[macos27-vision-ocr-bug](https://github.com/missuo/macos27-vision-ocr-bug)
