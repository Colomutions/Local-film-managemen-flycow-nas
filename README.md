# 幕境 NAS 服务

扫描支持按作品目录自动识别影集、重扫自动归并同目录旧独立条目、旧 `-影集` 目录去后缀后的索引迁移，以及自动/手动分集排序；显式人工拆分会保留。PC、平板增加未关联演员影片（排除 AI）和零影片演员筛选。schema 升级至 v37，先更新 NAS 再更新客户端。规则、接口和二次部署命令见 [目录影集与管理筛选](docs/目录影集与管理筛选.md)。

这是飞牛 NAS 的无界面影片服务。它提供健康检查、持久 `serverId`、viewer/admin 配对、受 token 保护的影片浏览、播放会话、Range 流和观看历史，并以 SQLite 管理媒体根、扫描结果、影片/分集元数据、分类、标签、海报、设备与备份。管理员影片 PATCH 已支持译名、原名、番号、结构化演员、简介、分类和标签；可选的受控源文件同目录改名默认关闭。

第一次部署请先阅读 [`docs/飞牛NAS小白部署指南.md`](docs/飞牛NAS小白部署指南.md)，其中包含目录说明、`.env`、镜像加速、最小启动、只读媒体挂载、扫描和常见故障处理。

管理员标签管理增加批量清空关联、批量删除与影片标签对照导入接口，减少逐条请求和数据库提交；诊断文件日志按短时间批次刷盘。需先更新 NAS，再更新 Windows 与 Android 平板。性能优化见 [机械硬盘性能与影集合并评估](docs/机械硬盘性能与影集合并评估.md)。

PC 与平板管理详情支持“组成影集”：同分类跨盘、可选主资料、演员/标签/收藏/截图合并、分集顺序预览，原影片隐藏；视频不搬迁，进度和历史保留。NAS 以事务完成合并，并校验播放、任务及资料冲突。规则、限制与 API 见 [详情页组成影集](docs/详情页组成影集.md)。手机普通详情页没有此管理入口。

## 技术选型

- **运行时：Dart 3.13.2 + `dart:io` HTTP。** 当前 Windows 服务已将协议核心的依赖边界抽离为 Dart 接口；本项目使用独立 Dart 进程与 `sqlite3` 持久层，避免引入 Flutter、Drift、Windows 路径或桌面生命周期。
- **镜像：`dart:3.13.2-sdk` 构建，Debian Bookworm 运行。** Intel N150 使用 `linux/amd64`；镜像不需要 NAS 的 GUI 或 Docker Socket。
- **安全：** 容器没有特权模式，使用可配置的 `PUID:PGID`，并启用 `no-new-privileges`。

NAS 使用独立 Dart 进程和独立 SQLite，不复制 Windows/Android 工程，也不与其它端共享数据库文件。Windows 管理端只能通过认证的 `/api/v1` HTTP API 管理 NAS 数据，不得直接读写 NAS SQLite。

## AI 资料识别边界

DeepSeek 影片资料识别仅在 Windows 本机影片编辑流程中运行。NAS 不运行模型、不保存 API Key，也不需要为 AI 配置环境变量或 Docker 服务；Android 只读取已保存的正式资料。当前远程 NAS 影片尚未接入 AI 候选或确认写入，现有管理员 API 仍只处理用户明确保存的影片资料。

## 配置与卷

1. 在 NAS 上将本目录放在应用数据位置（例如飞牛 Docker 的项目目录）。
2. 复制 `.env.example` 为 `.env`，并设置 `PUID`、`PGID` 和端口。`PUID:PGID` 必须对 `./data` 有写权限；它表示容器内进程访问 NAS 文件时采用的 Linux 用户/组编号。
3. 主编排文件挂载 `./data:/data`、可写小说库 `${NOVEL_ROOT:-./novels}:/novels` 和可写漫画库 `${COMIC_ROOT:-./comics}:/comics`。服务身份与设备令牌哈希保存在 `/data/state/server.json`；原始令牌和配对码不会写入该文件。

小说库只接收完整 UTF-8 TXT 文件。正文作为不可变内容对象保存在 `/novels`，索引、配额、幂等记录和删除审计保存在 `/data` 的 SQLite。`NOVEL_ROOT` 必须是可持久化且对 `PUID:PGID` 可写的目录；不要把它放在容器临时层。`MUJING_NOVEL_QUOTA_BYTES` 留空表示不设置逻辑容量上限，单文件默认上限为 64 MiB。

漫画库接收 ZIP、CBZ 和 PDF，提供完整上传、断点续传、列表、Range 下载及管理端替换和删除。`COMIC_ROOT` 必须是持久化且对 `PUID:PGID` 可写的目录；漫画原文件和登记库都保存在该卷，系统备份不复制漫画文件。`MUJING_COMIC_QUOTA_BYTES` 留空表示不设置逻辑容量上限，单文件默认上限为 2 GiB。容器内使用 `unzip` 和 `pdfinfo` 校验格式，工具不可用时漫画能力关闭。

旧版 Android 漫源下载生成的 ZIP 可能带有缺少压缩数据的空章节目录条目，上传完成校验时会报 `invalid_comic_content`。当前 NAS 在检查目录路径及零长度后，仅对普通文件执行解压完整性校验，兼容这些旧包并保留图片 CRC 校验。部署此修复后，可在 Android 任务中心重试失败的上传，无需重新下载漫画；Android 同时修正了新下载漫画的打包方式。此兼容不跳过损坏图片、路径越界或其他内容限制。

新上传的小说和漫画以可读文件名保存在各自的 `objects` 目录中：小说使用书名加 `.txt`，漫画使用上传的 `fileName`（Android 使用当前书名加原格式后缀，图片目录为 `.zip`）。例如依次上传同名不同内容的文件，会得到 `aaa.txt`、`aaa-1.txt`、`aaa-2.txt`；客户端标题和下载展示名不添加这个编号。非法字符会替换，过长的物理文件名按 UTF-8 字节数截短，保留扩展名和编号。相同内容仍去重，不另存副本。文件名映射随数据库持久化，发布沿用同盘改名，不增加整本复制或定时扫盘；主数据库 schema v34 只新增映射表，不改动旧文件。

使用时先更新 NAS，再更新 Android；Android 上传采用 `keep_both`，viewer 和 admin 均可保留同名不同内容，替换和删除仍仅 admin 可用。文件管理器可直接查看、复制这些原文件；服务依靠数据库记录定位文件，直接改名、移动或删除会使应用索引失效，清理书籍应使用管理端删除记录；手动放入文件也不会自动加入书库。旧摘要文件不自动迁移，仍可读取；需要改成新名称时，通过管理接口删除旧记录后重新上传，不能只删对象文件后直接上传相同内容。漫画清空需同时处理专属漫画目录内的登记库、临时会话和对象，停止容器后仅对确认过的漫画目录操作；不要为清漫画删除 `/data`、影片目录或其他共享目录。

Android 的 NAS 小说、漫画列表均默认按 `updatedAt desc`（更新时间从新到旧）分页，时间相同时再按 ID 降序稳定排序。当前页面没有排序切换入口。

漫画 ZIP/CBZ/PDF 支持按页在线读取，小说 UTF-8 TXT 支持按章节读取；上传可携带封面缩略图，客户端下载时可取回封面。主数据库 schema v35 增加小说封面字段，漫画登记库自动补充封面字段，保留旧条目及原文件。API、权限、缓存与兼容说明见 [在线阅读接口](docs/在线阅读接口.md)。

真实媒体目录尚未确定，因此最小服务默认不挂载。所有日常启动、构建、重启都使用唯一入口：

```text
sh bin/mujing-compose <compose 子命令>
```

它读取 `.env` 中的 `MUJING_DEPLOYMENT_MODE`，每次都携带唯一正确的基础文件和媒体/MDCNG 组合覆盖文件；不会再因为少写一个 `-f` 而丢失媒体或 MDCNG 挂载。可选模式为 `minimal`、`mdcng`、`single`、`single-mdcng`、`single-writable`、`single-writable-mdcng`、`dual`、`dual-mdcng`、`dual-writable`、`dual-writable-mdcng`。默认值为 `dual`。

启用真实媒体时，**双媒体盘是默认部署方式**：在 `.env` 设置两个已经存在的 NAS 目录：

```dotenv
MEDIA_ROOT_DISK1=/你的/NAS/媒体目录一
MEDIA_ROOT_DISK2=/你的/NAS/媒体目录二
MUJING_FIXTURE_MEDIA_RELATIVE_PATH=disk1/相对测试文件.mp4
MUJING_DEPLOYMENT_MODE=dual
```

然后使用固定入口启动：

```text
sh bin/mujing-compose up -d --build
```

该覆盖文件把两个媒体目录以**只读**方式挂到容器 `/media/disk1`、`/media/disk2`。扫描只读取该目录；默认不会修改源媒体。

### 默认双盘 + MDCNG 演员审核

如果还要在 Windows 端使用“审核 MDCNG 演员”，请在 `.env` 取消以下三项的注释，并将 `MDCNG_DATA_ROOT` 指向 **MDCNG 的 `config/data`**（该目录必须含有 `mdc_ng.db` 与 `Actress.db`，不要指向 `config.json`）：

```dotenv
MUJING_MDCNG_SOURCE_ID=你的MDCNG或Emby实例标识
MDCNG_DATA_ROOT=/你的/NAS/MDCNG/config/data
MUJING_DEPLOYMENT_MODE=dual-mdcng
```

默认双盘加演员审核同样由一个部署模式固定；以后构建、重建和重启都使用**同一条命令**：

```text
sh bin/mujing-compose up -d --build
```

它会将媒体只读挂到 `/media/disk1`、`/media/disk2`，并把 MDCNG `config/data` 只读挂到 `/imports/mdcng`。缺少其中任一环境变量时，Compose 会在创建容器前拒绝启动，而不是让 Windows 端稍后出现无法播放或无法读取演员资料的错误。

### 单媒体盘（仅在明确选择时）

单媒体盘只能在明确不使用默认双盘方案时启用。在未跟踪的 `.env` 中设置一个 NAS 绝对路径，并使用单盘覆盖文件：

```dotenv
MEDIA_ROOT=/vol2/1000/movies
MUJING_FIXTURE_MEDIA_RELATIVE_PATH=动漫/样片.mp4
MUJING_DEPLOYMENT_MODE=single
```

```text
sudo -H sh bin/mujing-compose build --pull=false
sudo -H sh bin/mujing-compose up -d --force-recreate
```

单盘目录只读挂载为 `/media`。Windows 管理端创建或绑定影片类别时，选择相对于 `/media` 的子目录。开启源文件改名或永久删除时使用对应的可写部署模式。

从单盘挂载迁移到双盘挂载时，已有 SQLite 条目的相对路径不含 `disk1/` 或 `disk2/` 前缀，首次启动后会显示为不可用。保留 `./data`，在 Windows 管理端将每个既有类别重新绑定到 `disk1/子目录` 或 `disk2/子目录` 后重新扫描；不要删除数据目录来“修复”路径。

### 永久删除影片源文件（默认关闭）

Windows 和 Android 平板在「从列表删除」里提供文件清单和二次确认。设置 `MUJING_ALLOW_SOURCE_DELETE=true` 并选择对应的可写媒体模式，重建容器后重新连接客户端。影集包含跨盘分集，已登记的手动海报、动态海报、截图，以及可确定归属的媒体目录配套文件随片清理。见[飞牛部署指南](docs/飞牛NAS小白部署指南.md#在-windows-和平板管理端启用永久删除)。

### 受控源文件改名（默认关闭）

只有需要从 Windows 管理员页面执行“同目录改名”时，用户才可在 `.env` 显式设置 `MUJING_ALLOW_SOURCE_RENAME=true`，并将 `MUJING_DEPLOYMENT_MODE` 改为 `single-writable` 或 `dual-writable`：

```text
sudo -H sh bin/mujing-compose build
sudo -H sh bin/mujing-compose up -d
```

这是对 NAS 源媒体写入的明确风险开关：服务仍只接受当前已扫描分集的相对路径，只能同目录改名、必须保留扩展名、拒绝路径逃逸和文件名冲突；不会移动或删除文件。成功后服务在一个 SQLite 事务内更新分集路径、标题和文件元数据；数据库更新失败时会尽力回滚文件名。未启用可写覆盖或开关时，专用 API 会明确拒绝请求。不要同时使用只读和可写媒体覆盖文件。

## 启动与验证

无媒体挂载的最小启动：先在 `.env` 将 `MUJING_DEPLOYMENT_MODE` 改为 `minimal`，然后执行：

```text
sh bin/mujing-compose up -d --build
```

健康检查：

```text
curl http://<NAS 局域网地址>:48291/health
```

预期响应：

```json
{"data":{"status":"ok","service":"mujing-nas","version":"0.1.0"}}
```

以下 `dart` 命令只适用于安装了 Dart SDK 的开发机；飞牛 NAS 宿主机默认不安装 Dart，出现 `dart: command not found` 属于预期。NAS 上应使用 Docker 构建验证，Dockerfile 会在构建阶段执行 `dart pub get` 与 `dart compile exe`：

```text
sh bin/mujing-compose build --pull=false
```

在开发机上可不依赖 Docker 运行最小测试：

```text
dart test/health_server_test.dart
```

`MUJING_ADVERTISE_URL` 可以为空。为空时已配对客户端仍可使用其手动保存的 NAS 地址，但服务不会提供连接/二维码 endpoint。确定 NAS 宿主机地址后，显式设置如 `http://192.168.1.20:48291` 并重新执行 `sh bin/mujing-compose up -d`；服务不会从容器网卡推导地址，并会拒绝 Docker `172.16.0.0/12` 地址。

## 升级、回退与异常启动

升级前，在飞牛 Docker 图形界面保留当前可用镜像版本，并确认 `./data` 持久目录和媒体只读挂载配置不变；不得删除数据卷、重建空数据目录或提交 `.env`。随后按当前是否启用媒体覆盖文件执行既有 `up -d --build` 命令，并通过 Docker 容器健康状态确认服务恢复。

若升级后未 healthy 或立即退出：停止继续重建，保留 `./data` 和当前日志；在 Docker 图形界面选择先前保留的镜像版本，以相同的 `./data` 和只读媒体挂载重新启动。不要执行带卷删除的 down 操作，不要覆盖 SQLite、恢复备份或操作源媒体。若日志显示数据库 schema 版本高于服务支持范围，应保持数据卷不变，改用支持该 schema 的服务版本。

本地预检可执行：

```text
dart run test/upgrade_guard_test.dart
dart run test/startup_integrity_test.dart
```

这些测试使用临时目录，分别验证重复迁移、未来 schema 拒绝、损坏状态/SQLite 的安全失败和残留备份临时目录保持；不替代真实 NAS 的镜像升级验收。

首次部署还要在未跟踪的 `.env` 设置 `MUJING_PAIRING_CODE`。它仅用于确认五分钟内有效的配对会话，不能提交或写入日志。

## 认证、浏览与播放 API

- `GET` / `HEAD /health`：无需鉴权；只返回状态、服务名和版本，不返回卷路径、令牌或连接地址。
- `GET /api/v1/server-info`：返回 Android 当前 DTO 所需的 `serverId`、`serverName`、`apiVersion`、`minimumClientVersion`、`pairingRequired` 和 capabilities。显式配置 `MUJING_ADVERTISE_URL` 时才额外返回 `connection.endpoint`。
- `POST /api/v1/pairing/sessions`：请求必须包含 `serverId`；可选 `requestedScope` 只能是 `viewer` 或 `admin`。省略 scope（Android 当前行为）固定创建 `viewer` 会话。
- `POST /api/v1/pairing/sessions/{id}/confirm`：请求 `pairingPassword`，成功响应包含 `deviceId`、`accessToken`、`expiresAt` 和 `scope`。令牌有效期当前为一年，持久化时仅保存 SHA-256 哈希。

`viewer` 用于 Android 浏览、播放和观看状态 API；`admin` 由 Windows 管理端显式请求。所有 `/api/v1/admin/*` 路由都会拒绝 viewer 为 `403 insufficient_scope`，不会把 Android 默认升级为 admin。

MDCNG NFO 可导入单视频影片或包含多个视频的影集。预览会列出每个有同名 NFO 的视频；默认选择此前确认过的来源，否则选择自然排序中的第一份。导入的标题、简介、演员、标签和海报属于整部影片，视频文件名及各自播放进度不变。NFO 未明确引用图片时，NAS 会查找视频同目录的 `poster.jpg`、`fanart.jpg` 和 `thumb.jpg`；目前只导入海报和 `fanart.jpg`（影片画廊），`thumb.jpg` 仅供预览。

分类管理的批量 MDCNG 导入由 NAS 后台逐部串行执行，扫描和批量导入不会同时启动。预览仅统计已扫描且至少有一个可用在线来源的影片，不遍历 NFO；分类数量仍会保留临时离线影片。批量操作补全空字段、更新之前由 MDCNG 导入的文本字段，保留人工修改的字段；扫描默认标题可被 NFO 标题替换。既有海报或画廊图片不会被批量覆盖。无法精确匹配的演员、标签会列为待核对，其他字段继续导入。多个演员名称或别名精确匹配到同一档案时按演员 ID 去重，避免重复关联使整部导入失败。没有 NFO 或解析失败的影片列为失败，可在任务完成后重试；重试时已没有可用来源的历史失败项会跳过。批量失败记录 `mdcng.batch.movie_failed` 日志，包含任务/影片 ID、异常类型、已知元数据校验错误或系统错误码，不记录 NFO 内容。任务进度在服务运行期间保留；服务重启后可重新运行同一分类，已导入的来源摘要避免重复写入。二次媒体扫描不会自动重读 NFO。

批量预览还返回 `categoryMovieCount`、`unavailableCount` 和完整 `unavailableMovies` 清单（影片 ID、片名、来源盘名称、相对路径及原因）。数量和可用性按影片 ID 统计：普通视频跨盘扫描会建立不同记录，旧记录未关联可用视频不代表整部影片没有来源。Windows 展示并可复制所有问题记录；来源盘离线、扫描记录不可用、空影集没有分集分别标注。单片问题项的 `matchingAvailableSources` 列出同分类中完整视频文件名相同（忽略大小写）、可用且在线的其他单片记录，供核对可能的重复项；不据此自动合并记录或跨记录导入 NFO。同名影集分集不参与匹配。以上状态来自扫描索引，预览不检查 NFO 是否存在；恢复来源后重新扫描，再刷新批量窗口。查看明细需同时更新 NAS 和 Windows；旧 NAS 仍返回数量时，Windows 会提示更新服务。

分类查询接口（`GET /api/v1/categories`、`GET /api/v1/admin/categories`）返回 NAS 全量 `movieCount`，支持 `sort=name|movieCount|directory`（默认名称，影片数量降序）。数量与影片墙按逻辑条目统计：影集按一部计，排除已归并来源和没有分集的单片，离线影片仍计入。手动空影集计入分类总数，但不参与 MDCNG 批量导入。修复分类数量受 Windows 已加载分页影响的问题，需同时更新 NAS 和 Windows；无需清库或重新导入。

正式受管理模式下删除分类，会在同一数据库事务中删除分类及目录绑定、其下影片（含空影集和隐藏归并来源）、分集索引、影片元数据与关联、收藏、进度、历史和 MDCNG 导入审计；先解除归并及审计限制引用，避免外键错误导致 HTTP 500。提交后清理 NAS 内部的影片海报和画廊副本。演员、标签、发行商、系列等公共资料及其他分类保留；源媒体目录内的视频、NFO、图片不删除。相关扫描排队或执行期间、MDCNG 批量导入期间拒绝删除。重新建分类并绑定原目录扫描可重建索引，但不自动恢复已删除的人工资料和观看记录。本次删除修复仅需更新 NAS。

分类路径被主动移除或改绑后，分类扫描完成时会清理已退出全部绑定范围的分集索引；没有剩余分集的相关影片也会移出索引，不再出现在影片墙、搜索和关联数量中。旧版本已经移除路径的分类，更新 NAS 后重新扫描一次即可清理。仍然绑定但临时离线的硬盘继续保留记录。跨盘影集保留其他来源的分集、影集 ID、资料和收藏；手动创建的空影集不受影响。扫描期间不能改绑该分类路径。

上述清理不删除源视频，但会删除被移除分集的进度、历史及 NFO 导入审计；整部影片退出索引时也会移除其元数据、收藏和关联。影片搬到新盘或新目录按新文件建索引，不根据同名自动迁移旧资料或播放历史。重新绑定旧来源并扫描可重新建档。扫描结果另返回 `removedEpisodes`、`removedMovies` 供核对清理数量。

管理员接口：`POST /api/v1/admin/mdcng-imports/preview` 接受 `movieId` 和可选的 `episodeId`；`POST /api/v1/admin/mdcng-imports/apply` 使用预览返回的 `episodeId` 与 `nfoContentHash`。批量接口为 `GET /api/v1/admin/mdcng-import-jobs/preview?categoryId=...`、`POST /api/v1/admin/mdcng-import-jobs`、`GET /api/v1/admin/mdcng-import-jobs?categoryId=...`、`GET /api/v1/admin/mdcng-import-jobs/{id}`，以及 `POST /api/v1/admin/mdcng-import-jobs/{id}/retry` 或 `/cancel`。

`capabilities` 是 NAS 端实际功能清单，而不是 token 权限的替代品。当前包含 `movies`、`playback`、`watchHistory`、`management`、`categories`、`actors`、`publishers`、`series`、`tags`、`mdcngNfo`、`mdcngActors`、`profilePackages`、`sourceRename`、`transcoding`、`novels`、`novelUpload`、`novelProgress`、`novelUploadResume`、`novelFormats`、`comics`、`comicUpload`、`comicUploadResume` 和 `comicFormats`。小说或漫画目录不可用时对应能力为 `false`，原因由 `capabilityStatus` 返回。Windows 和 Android 会先按能力清单启用页面和操作，再按 viewer/admin scope 授权；旧档案重新连接一次即可获得清单。`capabilityStatus.mdcngActors` 也只返回不含路径的状态码，用于区分未配置、目录不可达、数据库缺失或不可读。

浏览 API 由 NAS SQLite 和扫描结果提供：

- `GET /api/v1/movies`：返回影片摘要并支持查询译名、原名、番号、演员、简介、分类和标签；演员响应为 `{ "name": "姓名", "gender": "male|female|unknown" }` 对象数组，番号查询忽略大小写、空白、短横线和下划线。
- `GET /api/v1/movies/{movieId}`：返回影片详情与已扫描分集。
- `GET /api/v1/tag-paths`：返回当前标签层级路径。
- `GET` / `HEAD /api/v1/assets/posters/{movieId}`：受 Bearer token 保护，使用相对 `posterUrl`。
- `GET /api/v1/history` 返回持久化观看历史。

生产配置不会向浏览 API 暴露协议 fixture，也不会返回宿主机路径或容器内媒体路径。fixture 只保留给隔离的协议测试构造。

隔离的协议测试还可以把 fixture 显式绑定到一个真实媒体文件。该能力不用于生产影片库；必须同时启用媒体覆盖文件，并在未跟踪 `.env` 中设置：

```dotenv
MEDIA_ROOT_DISK1=/NAS/上的实际媒体目录一
MEDIA_ROOT_DISK2=/NAS/上的实际媒体目录二
MUJING_FIXTURE_MEDIA_RELATIVE_PATH=disk1/相对于媒体目录的/test.mp4
```

服务端只接受相对路径，拒绝绝对路径、`..` 路径逃逸，并在每次流请求时解析符号链接，确保最终文件仍位于容器 `/media` 根内。该配置可在部署时手动提供；本任务没有配置页面，也不会把宿主机路径返回给客户端。

- `GET /api/v1/favorites` 按影片列表的分页格式返回 NAS 收藏。已配对的浏览设备和管理设备可通过 `PUT /api/v1/favorites/{movieId}` 收藏，或通过 `DELETE /api/v1/favorites/{movieId}` 取消。收藏状态与管理端共用，重复操作结果一致。
- `POST /api/v1/playback/sessions`：viewer 创建直接播放会话，返回相对流 URL。
- `PATCH /api/v1/playback/sessions/{id}/progress`：viewer 写入当前进度，并更新持久化观看历史。
- `POST /api/v1/playback/sessions/{id}/screenshot` 将 JPEG、PNG 或 WebP 图片加入会话对应影片的预览图，单张最多 10 MiB。请求使用创建该会话的配对令牌，会话须已开始正式播放。响应返回截图 ID 和图片地址。
- `DELETE /api/v1/playback/sessions/{id}`：关闭会话。
- `GET` / `HEAD /api/v1/playback/sessions/{id}/stream`：支持无 Range 的 `200`、单 Range 的 `206` 和非法 Range 的 `416`，不把整文件读入内存。
- `POST /api/v1/movies/search`：在 SQLite 内完成关键词、标签、观看状态、分辨率和资料实体筛选后分页返回。兼容旧的单分类 `categoryId`；可选 `categoryIds`、`seriesIds`、`publisherIds`、`actorIds` 字符串数组，同一数组内按任一匹配，不同维度及其他条件之间按同时满足匹配。可选数组不存在时表示不限；字段一旦出现就必须包含 1 至 80 个现有实体 ID，空数组、空值、重复、畸形、超限或不存在的 ID 返回 `400 invalid_request`。

服务使用 `sqlite3` 在 `/data/db/mujing.sqlite` 建立版本化 migration、WAL 和 `media_roots` / `movies` / `episodes` 表。生产环境把容器 `/media` 作为只读边界，启动时不自动扫描；在 Windows NAS 管理页创建类别并绑定其子目录后，才会显式扫描该类别中的 `mp4`、`m4v`、`mkv`、`mov`、`webm`、`avi`、`wmv`、`flv`、`ts`、`m2ts` 与 `rmvb` 文件。类别目录不得相同、互为父子或经符号链接越出媒体根；扫描结果只保存稳定媒体根 ID 与相对路径，绝不向 API 返回宿主机路径。`MUJING_SCAN_ON_START` 仅保留给隔离的旧测试构造，环境配置中不再启用它。

扫描会通过有界 `ffprobe` 进程读取白名单媒体字段；探测失败时仍可保留影片，时长和分辨率允许为空。服务已经提供管理员 API，以及默认关闭的分集源文件同目录改名；不提供任意移动或删除源媒体的能力。生产配置始终以 SQLite 影片库为准。

## 管理员媒体根、扫描、元数据、分类标签与海报

当前仅实现以下管理员路由，所有路由都要求显式 `admin` token；缺少 token 为 `401 authentication_required`，viewer token 为 `403 insufficient_scope`：

- `GET /api/v1/admin/media-roots`：返回当前容器 `/media` 对应的服务内 `id`、名称、只读状态、启用状态和时间戳。响应不返回 `containerPath`、宿主机路径或容器路径。
- `POST /api/v1/admin/scan-jobs`：请求体仅接受服务端返回的 `{ "mediaRootId": "..." }`，创建一个 `202` 扫描任务。服务不接受、猜测或创建任意文件系统路径。
- `GET /api/v1/admin/scan-jobs` 与 `GET /api/v1/admin/scan-jobs/{id}`：读取当前进程内扫描任务的状态、文件数和可用分集数。扫描结果写入 NAS SQLite；任务状态本身在容器重启后不保留。
- `PATCH /api/v1/admin/movies/{id}`：接受 `title`、`originalTitle`、`catalogNumber`、`actors`、`summary`、`categoryId` 和 `tagPlacementIds` 中至少一项，经统一业务入口更新 NAS SQLite，并返回浏览兼容的影片详情。`actors` 必须是 `{ "name": "姓名", "gender": "male|female|unknown" }` 对象数组，姓名忽略大小写后不得重复。
- `PATCH /api/v1/admin/episodes/{id}`：仅接受 `title`，更新已扫描分集的 NAS SQLite 元数据；响应不包含 `relativePath`。
- `PATCH /api/v1/admin/episodes/{id}/source-name`：仅在可写媒体覆盖和 `MUJING_ALLOW_SOURCE_RENAME=true` 同时启用时执行同目录改名；保留扩展名、拒绝冲突和路径逃逸，并同步更新 SQLite。
- `GET`/`POST`/`PATCH`/`DELETE /api/v1/admin/categories`：管理 NAS 节点内的分类名称。分类绑定目录模式下，删除分类会清除该目录的影片索引但不影响媒体文件；传统元数据分类模式仅清空影片上的分类关联。
- `GET`/`POST`/`PATCH`/`DELETE /api/v1/admin/tags`：管理 NAS 节点内的标签名称。删除标签会级联删除其 placement 与影片关联，不影响媒体文件。
- `GET`/`POST`/`PATCH`/`DELETE /api/v1/admin/tag-placements`：用 `tagId` 与可空 `parentPlacementId` 管理标签层级；服务拒绝循环层级。
- `POST /api/v1/admin/movies/{id}/poster`：admin 将 PNG、JPEG 或 WebP 原始 bytes 上传为已扫描影片的海报。请求必须使用对应的 `Content-Type`，最大 10 MiB；响应仅返回相对 `posterUrl`。

默认媒体覆盖保持只读。扫描任务只能扫描当前已配置的 `/media` 根，使用媒体根 ID 和相对路径，本身不会执行源文件写操作。当前数据库 schema 为 v13；v13 会把旧的演员字符串数组转换为性别 `unknown` 的结构化演员，升级仍按顺序执行版本化 migration，并拒绝高于服务支持版本的数据库。

重复扫描同一媒体根时只刷新扫描得到的文件与媒体探测信息，不会覆盖管理员维护的影片译名、原名、番号、演员、简介或分集标题。

影片 PATCH 还可设置可空 `categoryId` 和完整替换的 `tagPlacementIds`。这些字段只能是服务端已有 ID；浏览 API 仍只返回分类 DTO、标签 DTO 和名称路径，Android 按名称做跨节点聚合时不使用这些节点内 ID。

海报写入持久 `/data/artwork/posters`，SQLite migration v4 只记录服务生成的海报文件名。替换海报会清理旧的同影片海报资产；`GET`/`HEAD /api/v1/assets/posters/{movieId}` 继续要求 Bearer token，绝不返回文件名或绝对路径。上传校验 MIME 白名单、大小和格式签名，不读取、写入或重命名 `/media` 中的源视频。

本切片的本地回归命令：

```text
dart run test/admin_api_test.dart
dart run test/taxonomy_api_test.dart
dart run test/artwork_api_test.dart
dart run test/devices_api_test.dart
dart run test/backups_api_test.dart
```

示例错误 envelope：

```json
{"error":{"code":"authentication_required","message":"A valid device token is required."}}
```

## 设备与备份

- `GET /api/v1/admin/devices` 与 `DELETE /api/v1/admin/devices/{deviceId}`：仅 admin 可查看脱敏的设备 ID、scope、受限平台值（`windows`、`android` 或 `unknown`）和过期时间，或撤销指定设备。撤销后该设备的原令牌立即失效；响应不返回令牌、令牌哈希或配对码。
- `POST /api/v1/admin/backups`：仅 admin 可创建备份，成功返回服务生成的备份 ID、创建时间与数据大小。备份使用 SQLite `VACUUM INTO` 生成一致性快照，并复制 `/data` 内的服务身份状态、可选配置和海报资产。
- `GET /api/v1/admin/backups` 与 `GET /api/v1/admin/backups/{id}`：仅返回备份元数据，不提供文件系统路径、备份内容下载或恢复操作。

备份绝不包含 `/media` 源视频，也不修改 SQLite 正常数据、海报或媒体文件。真实 NAS 上仍需验证 Docker 重建后的备份清单、SQLite 快照和海报资产可用性。

## 目录

```text
bin/                  进程入口
lib/src/              配置、HTTP 服务和业务模块
lib/src/library_models.dart    影片库模型；不依赖 SQLite 或文件访问
lib/src/library_database.dart  SQLite 连接、事务和资源版本；兼容原有影片库调用入口
lib/src/library/*_repository.dart  独立的迁移、扫描、查询、资料、分类、播放等存储职责
lib/src/library/library_values.dart  共用值处理；不访问数据库或文件
test/                 不依赖第三方包的本地测试
docker-compose.yml    最小服务与持久数据卷
bin/mujing-compose    唯一部署入口；由 .env 选择一个完整布局
docker-compose.media.dual.yml  双盘只读媒体卷
docker-compose.media.dual.mdcng-actors.yml  双盘 + MDCNG 演员审核一体化只读媒体卷
docker-compose.media.dual-writable.yml  双盘可写媒体卷
docker-compose.media.dual-writable.mdcng-actors.yml  双盘可写 + MDCNG 演员审核卷
docker-compose.media.yml  单盘只读媒体卷
docker-compose.media.mdcng-actors.yml  单盘只读 + MDCNG 演员审核卷
docker-compose.media-writable.yml  单盘可写媒体卷
docker-compose.media-writable.mdcng-actors.yml  单盘可写 + MDCNG 演员审核卷
```
## 逐片资料审核

Windows 和 Android 平板支持在影片详情或多选工具栏中审核 MDCNG、AVPeek、JAVTool 资料。新演员可逐人核实并随当前影片一起建立，也可在演员管理中单独建档。WhatsAV 后台采集已停用，保留历史数据。升级方法与覆盖规则见[逐片资料审核](docs/逐片资料审核.md)。
