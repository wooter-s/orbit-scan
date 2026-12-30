# 环拍建模 OrbitScan

原生 iOS 应用：开着相机绕物体转一圈，把它重建成带贴图的 3D 模型（USDZ），可以在 App 里旋转查看、用 AR 摆到桌上，也能导出 USDZ / OBJ / USDA 分享给 Blender、Reality Composer 等工具。

**交付状态**　SwiftUI 工程骨架和完整流程代码已写好，含 Xcode 工程、纯逻辑单元测试和 Mac 端高精度重建工具。代码在没有 Xcode 的环境里写成，**尚未编译、尚未在真机上跑过**，第一次用 Xcode 打开可能需要修几处编译错误。

## 为什么选 Apple Object Capture

| 方案 | 结论 |
| --- | --- |
| RealityKit Object Capture（`ObjectCaptureSession` + `PhotogrammetrySession`） | **采用**。Apple 为"绕物拍摄 → 生成 USDZ"专门做的，端上完成拍摄引导和重建，不需要服务器，输出直接能 AR 查看。 |
| 自研 SfM / MVS（COLMAP、OpenMVS） | 移植到 iOS 工作量大，效果不如系统方案。 |
| NeRF / 3D Gaussian Splatting 云端重建 | 效果好但需要 GPU 服务器，结果不是常规网格，暂不考虑。 |
| ARKit 场景网格（LiDAR mesh） | 精度只有厘米级，没有细节贴图，适合扫房间不适合扫物体。 |

应用提供三种输入，最后都交给 `PhotogrammetrySession`：

1. **引导拍摄（推荐）**　`ObjectCaptureView` 自动检测物体、画包围框、在合适的角度自动连拍。照片带 LiDAR 深度和重力方向，模型是真实尺寸。每拍满一圈会提示下一步：换高度再绕一圈、翻面拍底部（纹理少、不适合翻面的物体不提供），或者开始建模。拍摄中可以手动补拍一张；第一圈没拍满就结束会先确认；相机跟踪受限时让出位置给系统的引导层；切到后台自动暂停。
2. **录制环绕视频**　应用内用后置相机录 4K 视频，关闭防抖，快门最慢 1/120 秒，开拍时锁定对焦和白平衡（点按画面可先对焦）。取景框提示让物体占满画面；平视、俯拍、低角度三个高度各有一圈进度环，速度条超过 18°/秒变红，每绕完一圈、转太快时手机会震动。首次录制会先给三步说明。
3. **AR 采集**　用 ARKit 跟踪相机在空间里的真实位置，按"绕物体的方位角 + 高度"自动挑关键帧（方向每变化约 3.5° 存一张），提示离物体太远或太近。每张照片带重力方向；带 LiDAR 的机型还带深度图，模型是真实尺寸。直接存关键帧，不经过视频压缩。
4. **导入已有视频**　从相册选一段绕物体拍的视频。导入前先检查时长、分辨率和帧率，可以裁掉开头结尾。
5. **转台模式**　录视频时打开「转台」：手机固定在三脚架上、物体放在转台上转。这时陀螺仪测不到转动，改为按时长提示、按时间抽帧。

### 视频怎么变成照片

- **按角度抽帧**：应用内录制时同步记下转角轨迹（`motion.json`），抽帧时每转过约 4° 取一处，停下不动的那几秒不会产生重复画面。导入的视频没有轨迹，改为按时间均匀抽。
- **挑最清晰的一帧**：每处取前后 3 帧，用拉普拉斯方差挑最清晰的。
- **写入相机焦距**：录制时把相机视场角换算成 35mm 等效焦距写进每张 JPEG 的 EXIF；导入的视频尝试从 iPhone 视频元数据里读。
- **遵守本机上限**：照片尺寸和张数按 `PhotogrammetrySession.limits` 限制，超过上限的照片会被重建整张忽略。
- **写入重力方向**：每张照片旁边存一个同名 `.json`，记录拍摄时的重力向量（AR 采集还有 `.depth` 深度图）。重建时逐张构造 `PhotogrammetrySample`，模型能自动正立。
- **去掉重复画面**：按时间抽帧（导入视频、转台模式）时，和上一张几乎一样的画面（停顿处）会被去掉。
- **更快**：所有候选时间按顺序一次交给 `AVAssetImageGenerator.images(for:)`，先用缩小的画面打分，只有选中的帧再按输出尺寸取一次。
- 按顺序（`sampleOrdering = .sequential`）、高特征敏感度重建。

- **剔除模糊帧**：清晰度取画面中央 60%、缩到 640 宽计算；全部选完后，明显比前后邻居模糊的帧再剔除一遍。

转角用陀螺仪角速度在重力方向上的投影积分得到，竖着拿手机时也不会像欧拉角 yaw 那样因万向锁跳变；圈数和抽帧只计沿主方向真正绕过去的角度，手抖来回晃不会被算成多转。

抽帧完成后先给一张**拍摄体检**：照片数、模糊比例、时长、绕过的角度、平均转速、拍到的高度、手机温度，不合格项给出原因，可以重拍或仍然建模。

## 设备和系统要求

| 能力 | 要求 |
| --- | --- |
| 编译 | Xcode 15 及以上（推荐 Xcode 16+），iOS 17 SDK |
| 引导拍摄 | iOS 17+，带 LiDAR 的 iPhone 12 Pro 及之后的 Pro 机型，或带 LiDAR 的 iPad Pro |
| 本机重建 | 同上（`PhotogrammetrySession.isSupported` 为真），在 iPhone 上只输出 reduced 精度 |
| 录制 / 导入视频 | 任意 iOS 17 设备；不能本机重建的设备入口会注明"仅抽帧"，照片可一键打包发到 Mac 重建 |
| Mac 高精度重建 | macOS 14+，Apple 芯片的 Mac（或带 4GB 以上显存 AMD 显卡的 Intel Mac） |

模拟器可以打开界面，但没有相机和 Object Capture，引导拍摄和重建会显示"不支持"。

## 运行

1. 用 Xcode 打开 `OrbitScan.xcodeproj`。
2. 在 `Support/Signing.xcconfig` 里把 `SCAN_BUNDLE_ID` 改成自己的反向域名，`DEVELOPMENT_TEAM` 填自己的团队 ID（也可以在 Xcode 的 Signing & Capabilities 里选）。
3. 连上 LiDAR 机型的 iPhone，选择 `OrbitScan` scheme 和这台设备，点运行。首次启动会请求相机权限。

## 怎么拍出好模型

- 物体放在纹理简单、不反光的桌面上，四周留出走动空间，光线均匀。
- 走近到物体占满取景框，绕物体慢慢走一整圈，每圈 20 秒以上，速度条保持绿色。
- 换高一点、低一点的角度各绕一圈；引导拍摄里点「再拍一圈」，还可以把物体翻过来拍底部。
- 透明、镜面、纯色无纹理的物体很难重建。
- 用系统相机拍好再导入时，请关闭防抖、不要变焦。

## 建模结果

模型页可以拖动旋转，角落里显示尺寸（引导拍摄为真实尺寸，视频建模只有比例）和三角面数。重建时如果有照片没用上、拼接不完整或内存不足被降采样，会在模型下方给出补拍建议。拍摄和重建期间屏幕不会自动锁定。

建模时顺带请求每张照片的相机位置（`.poses`）。没算出位置的照片按它拍摄时的方向和高度归类，模型页会指出"从起点绕到约 90°～135° 处的俯拍画面有 6 张没对上"。录视频和 AR 采集的扫描可以点「补拍一段」，只拍缺的角度，照片接着编号追加到同一个扫描，再重新建模。

导出时文件用物体名称命名，在后台执行：USDZ 直接复制；OBJ 由 ModelIO 转出后，从 USDZ 包里把贴图解出来、补进 `.mtl`，整个文件夹打成 zip；USDA 是文本格式的 USD。

建模失败时会说明常见原因，并提供：换一组参数重试（最多三组：关闭自动抠图、调整特征敏感度、不按顺序匹配，每次清空中间结果）、重新拍一段、打包照片发到 Mac。引导拍摄的照片超过本机上限时，会从各圈均匀挑出上限以内的照片建模，而不是只用前面几圈。取消或失败后的空记录会自动删除；抽帧失败但原视频还在时，详情页可以重新抽帧。

## 在 Mac 上生成更高精度的模型

iPhone 上的重建只能输出 reduced 精度。想要细节更好的模型：

1. 在扫描详情、体检页或失败页点「打包照片发到 Mac」，把 zip 隔空投送到 Mac 后解压。视频扫描可以选「原分辨率重新抽帧后打包」：从原视频按每 2.5° 重新取原尺寸的画面（最多 400 张），不受手机重建上限限制。也可以在「文件」App →「我的 iPhone」→「环拍建模」→ `Scans` 里直接找到 `Images` 文件夹。
2. 在 Mac 上运行：

~~~sh
cd Tools/MacReconstruct
swift run -c release orbit-reconstruct ~/Downloads/Images ~/Desktop/Model.usdz --detail full
# 输出路径不以 .usdz 结尾时生成带贴图的 OBJ
swift run -c release orbit-reconstruct ~/Downloads/Images ~/Desktop/Model-obj/ --detail full
~~~

`--checkpoint <目录>` 保存中间结果，中断后再次运行会接着算；结束时会列出没用上的照片数量和原因。照片旁有 `.json` / `.depth` 附加数据时会一并使用。

`--detail` 可选 `preview`、`reduced`、`medium`、`full`、`raw`。`raw` 输出未简化的网格和全部贴图，文件很大，适合再进 Blender 处理。环拍建模抽出的视频帧会被自动识别并按顺序匹配。

## 目录结构

| 路径 | 内容 |
| --- | --- |
| `App/OrbitScanApp.swift` | 入口 |
| `App/Views/` | 首页、扫描流程、进度、模型预览与导出、历史扫描详情 |
| `App/Capture/` | 引导拍摄（`ObjectCaptureSession`）、视频录制与进度环 |
| `App/Reconstruction/` | 视频抽帧、`PhotogrammetrySession` 重建 |
| `App/Export/` | 用 ModelIO 把 USDZ 转 OBJ / USDA |
| `App/Library/` | `Documents/Scans` 下的扫描记录 |
| `Shared/` | 不依赖 UIKit 的纯逻辑：按时间 / 按角度的抽帧计划、清晰度、转角积分与环绕覆盖、焦距换算、目录布局 |
| `Tests/` | `Shared/` 的单元测试 |
| `Tools/MacReconstruct/` | Mac 端高精度重建命令行工具 |
| `Tools/gen_xcodeproj.py` | 增删 Swift 文件后重新生成 Xcode 工程 |
| `Tools/check.sh` | 单元测试 + 不签名 Release 编译 |

每次扫描保存在 `Documents/Scans/scan-<时间>/`：`Images/` 是重建输入，`Checkpoint/` 是中间结果，`Model.usdz` 是成品，`Export/` 是导出的其他格式。

## 验证

在装了 Xcode 的 Mac 上：

~~~sh
swift test             # 只跑 Shared/ 的单元测试
./Tools/check.sh       # 单元测试 + iOS Release 编译 + Mac 工具编译，不签名
~~~

增删 `App/` 或 `Shared/` 下的 Swift 文件后，运行 `python3 Tools/gen_xcodeproj.py` 重新生成工程文件，再提交。

## 已知限制

- 手机上导出的 OBJ 由 ModelIO 从 USDZ 转换，复杂材质可能只保留几何和基础贴图；需要完整贴图的 OBJ 请用 Mac 工具输出。
- 录视频、导入视频的模型没有真实尺寸；纹理少的物体可能对齐失败。AR 采集在带 LiDAR 的机型上有真实尺寸。
- 重力向量按"x 向右、y 向上、z 指向屏幕外"的相机坐标写入。Apple 文档没有写明 `PhotogrammetrySample.gravity` 采用的坐标约定，如果真机上模型反而倒置，需要调整这里的方向。
- AR 采集的关键帧按本机重建的尺寸上限保存，原分辨率打包只对视频扫描可用。
- 重建时应用需要保持在前台，切到后台可能被系统中止，界面会提示；中止后可以在历史记录里重新点「在本机重建」，会复用 `Checkpoint/`。
- 代码在没有 Xcode 的环境里写成。RealityKit 接口已对照 Apple 官方文档核实；iPhone 视频元数据里的焦距键名、SceneKit 读取 USDZ 的单位按经验写成，需要真机确认。
