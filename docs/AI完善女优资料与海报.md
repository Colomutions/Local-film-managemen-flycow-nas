# AI 完善记录与海报

## 先选使用方式

| 需求 | 在哪里操作 | 需要什么 |
|---|---|---|
| 只把现有照片做成 600 × 900 海报 | 女优管理 → AI 完善旁的菜单 → 仅制作海报 → 使用真实写真 | 有合适正面半身或全身照时本地排版，只有大头照时需要图片模型 |
| 联网补资料并用真实照片排版 | AI 完善记录 → AI 设置，保留默认 OpenAI 和真实写真 | 填 OpenAI API Key。DeepSeek 可以留空 |
| 用 DeepSeek 查资料 | 切换联网资料模型并保存 | 填 DeepSeek API Key |
| 没有合适写真时允许创作 | 将默认海报改为 AI 创作，或在仅制作海报中选择创作风格 | 所选生图服务的 API Key 及相应图片模型权限，单独计费 |

默认文本模型为 `gpt-6-luna`。同一基础地址下，密钥留空保留原配置，删除按钮在保存后生效。请通过可信网络或 HTTPS 连接 NAS，尤其是输入密钥时。手动获取列表或提交设置时，客户端会将新填写的对应密钥发给 NAS。客户端不持久保存密钥。

## 使用 Grok 生图

更新 NAS 和客户端，在「AI 完善记录 → AI 设置 → 生图服务商」选择「Grok / 兼容中转」。填入该服务的 API Key，保留默认模型 `grok-imagine-image-2.0` 或点「获取 Grok 图片模型列表」选择可用模型，然后「保存到 NAS」。两端共用这项设置。原有资料服务商和 OpenAI 图片模型会保留。旧版 NAS 不显示生图服务商选项。

官方基础地址为 `https://api.grok.com/v1`。使用中转时请填写支持 Grok 图片协议的地址和独立密钥，在「Grok 请求路径」核对列表、生成和编辑接口。仅支持文生图时，请关闭「创作时使用参考图」。开启时会将可用参考照片上传给所选服务。参见 [Grok 图片接口](https://docs.grok.com/developers/rest-api-reference/inference/images) 和 [模型列表](https://docs.grok.com/developers/rest-api-reference/inference/models)。

使用 Grok 中转时，默认图片列表 `/image-generation-models` 返回 404 或 405，幕境会在同一基础地址尝试一次 `/models`。若基础地址已含 `/v1`，列表路径只填 `/models`。其他自定义路径保持原样。新版客户端会把成功的通用路径带入设置，点击「保存到 NAS」才会写入。通用列表会优先展示名称像图片模型的选项，能获取列表不代表有生图或编辑权限。获取列表不会上传照片或调用生图接口。

仍然优先用合适的真实写真本地排版，厂商标志流程不变。Grok 也会审核内容，未通过时不会自动改用其他服务，已查到的资料仍可审核应用。参见 [Grok 图片生成说明](https://docs.grok.com/developers/model-capabilities/images/generation)。

服务端用 `imageProvider` 选择 `openai`（默认）或 `grok`。Grok 密钥独立加密，变更基础地址需重新填写或删除旧密钥。官方模型列表使用 `GET /image-generation-models`。两类生图请求都用 JSON，按 2∶3 请求同步 Base64 图片。编辑请求用 `image.url` 传递参考图的 Data URL。最终由 NAS 排版输出 600 × 900。

官方默认模型按 1K 预留预算，试用 0.04 美元、正式生成 0.06 美元、参考图另加 0.01 美元。收到官方 `usage.cost_in_usd_ticks` 后按返回值折算，缺少用量时保留预留金额。自定义中转按既有未知费用处理。参见 [模型费率](https://docs.grok.com/developers/models/grok-imagine-image-2.0) 和 [用量换算](https://docs.grok.com/developers/cost-tracking)。

## 配置 OpenAI 兼容中转

更新 NAS 和客户端后，在「AI 完善记录 → AI 设置」填入中转平台提供的基础地址、密钥、文本与图片模型 ID。配置保存在 NAS，Windows 和平板共用。所有请求从飞牛容器发出，无需设置 Windows 或飞牛的 `OPENAI_BASE_URL`、`OPENAI_API_KEY` 或安装 OpenAI SDK。基础地址、模型名与路径请按中转平台的接口文档填写，不要在 URL 中填写密钥。地址必须能从容器访问，容器的 localhost 指容器自身。

下面以 `https://relay.example/v1` 为例。展开「请求路径与协议」可修改每一项并预览最终地址。前缀和路径直接拼接，`/v1` 只填一次。请求路径不能包含域名、参数、片段或上级目录。

| 用途 | 默认路径 | 说明 |
|---|---|---|
| 模型列表 | `/models` | GET 手动获取可选模型 ID，不生成内容 |
| 文本资料 | `/responses` | POST。若使用 Chat Completions，切换协议后默认路径改为 `/chat/completions`。需要支持联网能力和检索记录或链接引用 |
| 文生图 | `/images/generations` | POST JSON，完整地址为 `https://relay.example/v1/images/generations` |
| 参考图编辑 | `/images/edits` | POST multipart，上传字段为 `image[]`。中转仅支持文生图时请关闭「创作时使用参考图」 |

图片接口需要同步返回 `data[0].b64_json`。不支持仅返回 URL、异步任务 ID 或流式响应的中转。中转若按模型计价，先核对其实际模型 ID 和费率。DeepSeek 官方服务独立使用官方地址和密钥。切换 OpenAI 基础地址后须重新输入该地址对应的密钥或删除原密钥。请求不跟随重定向。HTTP 会明文传输密钥、提示词及可能上传的照片，启用前需明确接受风险，优先使用 HTTPS。

「试发一条文本」和「试生成一张图」会先提示确认，再保存并分别发起一次可能收费的请求，使用短消息或低画质茶壶图，不上传人物资料或照片，不改动档案。测试不自动重试。文本试用不会验证联网检索，图片试用不验证参考图编辑。个别中转不提供模型列表，可直接按已知模型 ID 试用。中转计费记为未知，按每次文本 0.05 美元、图片 0.30 美元预留预算，实际扣费请看中转平台账单。可运行 `dart run test/actor_ai_relay_test.dart` 在本机模拟中转。

## 手动获取和选择模型

1. 在「AI 设置」填写基础地址和对应的 API Key。如果 NAS 已保存该地址的密钥，可以留空。按需展开「请求路径与协议」核对列表路径。
2. 点「获取模型列表」。NAS 用 GET 获取列表，不发人物档案或图片，不保存正在编辑的设置。列表只在本次打开设置期间有效，改地址、列表路径或密钥后应重新获取。
3. 输入关键词搜索并选择文本模型。点图片模型输入框右侧的搜索图标，可以从同一份列表选择图片模型。OpenAI 兼容服务返回的 ID 未必包含能力说明，请按实际用途选择。没有列表接口时，可手填模型 ID。DeepSeek 官方只列出幕境已适配的资料模型，生图服务商可以独立选择。
4. 按需调整「文本推理强度」并点「保存到 NAS」。默认跟随模型，省略强度参数。更高强度可能增加耗时和费用。模型不支持当前档位时会回到默认值。中转别名的可选档位以平台实际支持为准。两端共用保存的配置。

## 诊断失败

「查看详情」会分开显示资料和海报的失败步骤。新任务的拒绝记录包含模型、步骤和 HTTP 状态。HTTP 400 会尽量显示可识别的错误码、参数和排查建议，无法安全识别时只保留通用说明，不显示原始响应。早期记录无法恢复服务商错误详情。查看记录无需重新提交任务。

普通文本试发成功只能确认基本文本调用。正式资料查询需要联网工具及检索记录。出现「查找真实写真」失败时，先检查是否有可用照片，这一步不调用图片模型。

OpenAI 兼容的 Responses 正式查询会要求联网检索，并省略部分中转站拒绝的 `max_tool_calls` 参数。单次请求的工具调用次数由服务商控制，可能超过两次。NAS 仍按原有每日预算预留和记录用量，实际费用以服务商账单为准。

模型和推理强度通过现有管理接口扩展。`op=models` 要求当前配置版本和服务商，接收待验证的地址、路径和可选新密钥。只返回去重、排序后的模型 ID。列表不写入数据库。旧版客户端仍可使用 `op=test` 检查当前模型。参见 [OpenAI 模型列表](https://developers.openai.com/api/reference/resources/models/methods/list)。

设置 `reasoningEffort` 仅用于 OpenAI 兼容文本请求，Responses 发送 `reasoning.effort`，Chat Completions 发送 `reasoning_effort`。默认值为 `default`。服务端给出常用模型的强度选项，Astra 6.3 从 low 到 max，Luna 和 Terra 还支持 none。参见 [推理强度](https://developers.openai.com/api/docs/guides/reasoning)。

### 飞牛提示 Permission denied '/app/poster.py'

在飞牛宿主机的 SSH 终端执行以下命令。默认容器名为 `mujing-nas`。命令仅修改当前容器内排版脚本的权限，然后按服务运行用户测试合成图片，并只读检查失败任务的缓存。无需重启、输入 API Key 或调用图片接口。

```sh
sudo docker exec -u 0 mujing-nas chmod 0644 /app/poster.py && sudo docker exec -w /app mujing-nas python3 -B -c '
import io, json, sqlite3, poster
from PIL import Image
b = io.BytesIO()
Image.new("RGB", (1024, 1536), "gray").save(b, "PNG")
out = poster.compose(b.getvalue(), "测试", "Test")
out.save(io.BytesIO(), "JPEG")
print("POSTER OK", out.size)
db = sqlite3.connect("file:/data/db/mujing.sqlite?mode=ro", uri=True)
rows = db.execute("SELECT j.payload, length(r.bytes) FROM actor_ai_renders r JOIN actor_ai_jobs j ON j.id=r.job WHERE j.status IN (?,?) ORDER BY r.rowid DESC", ("failed", "partial")).fetchall()
db.close()
print("CACHE COUNT", len(rows))
for data, size in rows:
    job = json.loads(data)
    print("CACHE", job.get("name"), job.get("created"), size, "bytes")
'
```

看到 `POSTER OK (600, 900)` 且 `CACHE` 中有对应姓名、创建时间和非零字节数时，在原任务列表点「重新执行」或「重试失败项」。时间为 UTC。若缓存缺失，重试可能再次请求生图。「重新制作海报」会清除该任务的原图缓存。请勿在排查时选择此项。

直接修改容器的权限只对当前容器有效。下次更新请同步新版 Dockerfile 再构建，镜像会设置脚本权限并以普通用户验证导入。

## 更新飞牛 NAS

1. 停止旧版服务并备份完整的数据卷，至少包括数据库、图片和配置。保留原来的媒体挂载、权限、部署模式和环境变量。将本轮 NAS 项目文件同步到部署目录，包含 Dockerfile、poster.py、pubspec 文件、lib、bin 以及原项目的 scraper 等内容。
2. 在原部署目录按原有权限运行以下命令。镜像增加 Python、Pillow、OpenCV 和中日韩字体，更新时需要能下载构建依赖。

```sh
sh bin/mujing-compose build --pull=false
sh bin/mujing-compose up -d --force-recreate
sh bin/mujing-compose ps
```

3. 更新 Windows 和平板客户端，用管理员身份重新连接。确认服务信息中的 `capabilities.actorAi` 为 true。旧版服务器仍可使用原有审核。首次可先选一张现有照片，用「仅制作海报」验证排版，不产生 AI 费用。
4. 后续请单独安全备份 `/data/actor-ai.key`。首次写入密钥时 NAS 自动创建该文件，用它对数据库中的 API Key 做 AES-256-GCM 加密。常规应用备份不带这个文件。换机后需恢复相匹配的文件或重新设置 API Key。恢复旧数据库可能恢复当时等待中的队列，恢复前请先核对可能重复执行的任务。升级回退需要恢复相应的旧镜像与同一时点的备份。

## 厂商、厂牌与系列

在「AI 完善记录」右侧按类型筛选。选择「厂商」可查看厂商、独立厂牌及标有「系列资料」的任务。点「新建任务」可以切换女优或厂商，勾选多个档案。厂商和系列详情也能单独发起完善。

- 影片审核确认应用后，所选的发行商、制作商、厂牌和系列按需建档并排队。仅选制作商不会改变影片的发行商。厂商按展示名查重，不用 AI 推测上下级或合并厂牌。不同名称的制作商和厂牌各有自己的 ID、资料和海报。
- 影片审核触发的任务只自动写入空缺。厂商可补原名、国家或地区、成立时间、官网、简介及海报。系列可补原名、中文译名和首次发行时间。日期允许只精确到年或月。没有可信结果时保留空白，不把单部影片日期作为系列首发日期。
- 同一档案在任务排队后改动过的字段会跳过，即使改回原值也会保留。无变化的重复审核会复用任务。部分成功时可以重试失败项。
- 手动发起的任务先审核再应用。已有海报默认不勾选。厂商海报优先使用该档案已有标志或受信来源中对应厂牌的 Logo。缺少可用标志时使用完整名称排版，尺寸为 600 × 900。系列继续使用原有海报。
- 列表「品牌标志」表示实际用过图片素材，包括档案原图、官网标志和来源图片。「名称排版」使用厂牌全名，旧记录中的「首字母排版」仍保留。已有海报不会自动替换，需重做时到厂商详情选择「仅制作海报」。
- 厂商墙同时保留主牌和子牌。双方详情可以按 ID 互相跳转。在有效影片上分别署名制作商和厂牌时会列为候选，显示共同署名的影片数量。点「确认关联」建立关系，点「解除关联」后不会再自动关联该组合。每个子牌最多一个主牌，影片归属、资料和海报各自独立。
- 女优写真优先采用身份匹配的正面写真，构图以半身至大腿为主。随机创作不再抽到风衣，指定服装仍然可用。

### 服务兼容与存储

先备份 NAS 数据目录和受管图片。启动新版服务时自动创建 company_ai_info、company_ai_versions、publisher_brands 三张表和字段修订触发器。厂商海报仍使用 publishers.logo_asset_id，系列复用已有列。队列、历史和用量都沿用 actor_ai_jobs 等现有表，不回填历史档案。

- 厂商详情返回 brandRelations。管理员用 op=brandRelation 提交 maker、label 两个 ID、relationVersion 和布尔值 link。厂商资料任务只核对已共同署名的候选。仅信任受支持厂商官网具名机构明确声明的 brand 或 subOrganization 结构化数据。核对通过的关系随自动补缺或手动应用写入。名称相似、共同署名、第三方描述和 AI 推测均需保留为未确认状态。解除决定优先。
- 官网标志按展示名匹配已核对的图片地址。SODSTAR 仅对[官方换标公告](https://news.sod.co.jp/adultvideo/whats-new/133643/)中校验值相同的对照图取新版标志。[SODクリエイト](https://corporate.sod.co.jp/business/sodcreate/) 使用独立图片。其他来源还包括已绑定的资料页及至多三个关联番号对应的精确署名。下载或解码失败时继续下一来源，跳过排版后的旧海报。
- 服务能力 companyAi 表示支持厂商和系列任务。旧客户端调用 list 仍只返回女优。新版传 includeCompanies=true，同时获取 type=actor 和 type=publisher 的任务。
- 影片审核预览返回 canCreateLabels=true。应用时传 createLabels=true 允许按所选 maker 和 label 建档并分别关联。前端确认创建发行商、系列仍用 createMissingProfiles。影片应用与补缺任务入队使用同一事务。
- 手动 enqueueCompany 传 ids，默认是厂商 ID。series=true 时传系列 ID。mode=brand 或 none 控制是否制作厂商海报，posterOnly=true 仅制作海报。fillOnly 仅由服务端为影片审核触发的自动任务设置。
- 批量提交厂商记录时带 type=publisher、publisherId 和对应的 seriesId（系列任务）。每项仍需 id、version、selected。photoAssetId 指向当前任务生成的厂商海报。手动任务先验证所有已勾选项的版本，冲突时整条跳过。
- 联网查询复用 NAS 文本模型、每日限额和请求用量记录。厂商标志不会使用模型给出的任意图片地址。自动任务仅在查询返回身份匹配与联网检索记录后接收模型字段。缺少密钥或文本查询失败时，海报可以独立成功。按需手动重试失败项。

## 新资料的取值规则

核对演员身份后，按已确认来源的顺序取第一组完整三围。专业资料库之间数值不同也保留第一组。已有完整候选时，不再让模型覆盖三围。缺少完整记录时，再由联网检索优先参考可信 AV 专业库，不指定站点。不会把多个来源的单项数字拼成一组。

「出道原因」仅指本人公开陈述的入行动机。AVPeek 和 MDCNG 的出道作品不再作为原因导入。保留原有接口字段 `debutDescription` 和数据库列，无需迁移或重写旧档案。默认补缺不会覆盖已有描述。

正式档案原有的空字段保持空白。活动期间、官网、来源简介不参与 AI 查询，原有历史档案保留。新任务在成功联网查询后返回 `missingFields`。仅制作海报、资料查询出错、补缺时跳过的已有值不会标为缺失。旧任务不回填。客户端把这些项目显示为「没有查到」，不纳入编辑、勾选或批量应用。查看缺失项不触发新的收费请求。

## 日常操作

- 详情点「AI 完善」立即入队。演员墙长按卡片进入多选，再点卡片增减。跨页保留选择，搜索框右侧显示「AI 完善」。清空选择或取消最后一项即退出。默认补空缺，菜单里的「重新查询完整资料」也核对非空字段。已有资料和海报仍默认保留。
- 「网络新增演员」按中文、日文或罗马字查找，核对站点身份和别名后，启用「AI 完善后自动建档」。显示名必填。若在影片审核中选择新建，只有最终应用该片才提交任务。切换来源或取消预览都不建档。选择已有档案只做关联。不开启 AI 时沿用原流程。
- 记录页显示 NAS 队列，可搜索、按状态筛选、设为下一位、上移、下移、中断或重试。重排只影响等待项。设备关闭后 NAS 继续处理。两站有共同的已确认来源编号时，多片复用同一新建任务，成功后追加关联。仅有同名不会合并。遇到重复绑定须核对档案。
- 已有档案打开「查看详情」，可编辑候选并逐项勾选，海报独立选择。身材输入一个字母，三围填三组数字。保存选择后可跨端继续或批量应用。批量操作只处理当前筛选中已选且状态、版本相符的项目。出现冲突时取消该字段或重新查询。
- 部分失败时可看成功结果，重试保留已完成步骤。自动建档只有资料和海报都成功才会写入。失败或取消不会回滚影片其他字段。外部请求中断后可能仍计费，NAS 不接受迟到结果。若服务重启时未取得明确结果，核对账单再重试。
- 真实写真使用当前档案的原图或已核实身份的来源照片。按来源绑定 ID，或姓名加生日等独立信息核实，单凭同名不会取图。单独做海报不调用文本模型，不写入其他资料。选择「使用真实写真」时，正面半身优先于可裁剪的全身照。只有大头照时改用已配置的图片模型生成。没有照片、构图无法判定或来源故障时保留重试入口。
- `mode=creative` 允许没有合适写真时创作。NAS 从已核实的 JAVTool、AVPeek 人物资料及可用的写真区选图，结合图片说明、单人正脸、清晰度及半身构图筛选。没有合适写真才按所选风格创作，镜头正对人物，取景到腰部至大腿中段。开启参考图时只在创作分支上传可用参考照。来源暂时不可用且无合适图片时先提示重试。已有生成原图缓存的重试只重新排版。
- 海报均为 600 × 900。真实写真按人脸位置取景。AI 创作的 2∶3 竖图保留完整画面，其他比例按最大可用区域裁切。排版时用 OpenCV 核对正脸及双眼，未能确认时不写入候选海报，成功的资料仍可应用。遮挡、光线或角度可能导致漏检。普通重试复用已缓存的原图，需要新图时选择「重新制作海报」。提示检测组件不可用时先检查 NAS 的 python3-opencv、opencv-data 和级联分类器文件，再重试。列表及详情的 `posterSource` 表示实际来源，`mode` 保留提交选项。旧记录没有该字段时按原选项显示。

## 直接应用、重复应用和删除

- 「仅做海报」可在列表点「应用」直接写入本次海报。每条记录都提供「查看海报」，支持缩放。任务尚未生成海报时按钮置灰，已有档案图不作为候选预览。
- 同一条记录可以多次应用。每次应用后清空勾选，保留全部候选。再次打开或加入批量审核，可重新选择任何一项，包括已应用的资料和海报。详情里可以修改候选值。只会覆盖本次勾选的内容，无需重新请求模型。相同值可再次确认，不计入替换数量。
- 单条应用直接覆盖本次勾选的内容，批量应用仍有最终确认。预览后字段有变动时，重新打开记录核对再勾选即可。没有撤销操作，已有档案可通过正常编辑修改。
- 点行尾垃圾桶或勾选多条后点「批量删除」。确认后两端同步移除记录，保留正式档案、影片关联、已生效海报及用量记录。正在执行的任务需要先取消。删除后无法继续使用该记录的候选结果。

服务端 list 声明 deleteRecords=true。delete 传 id、version，batchDelete 逐条传相同引用，返回 changed 与 failures。批量删除不复用旧版 batch 操作。已删除记录无法查看、重试或应用。删除会清理中间渲染缓存，保留受管图片以及厂商标志来源与自动补缺去重信息。

repeatApply 表示可重复应用，canReview 只取决于是否有可用候选、任务状态和身份。remaining 仅供旧客户端展示。每次应用累计 after 和 afterRevisions，保留初始快照。客户端回传 detail、batchReview 或仅做海报列表项中的 reviewVersions。NAS 在提交时校验所选字段。旧客户端继续校验保存的基线。自动建档和自动补缺结果也可在预览后明确勾选再次应用，自动执行时仍只补空缺。

## 失败重试和关联已有档案

- 可跨页勾选「部分失败」「已失败」「已取消」的任务，点「批量重试」选择「AI 完善」「重新查询完整资料」或「重新制作海报」。在确认窗口核对任务和跳过数量，返回不会提交。普通完善继续未完成的步骤。重新制作海报时，女优共用本次选择的写真方式或创作风格，厂商使用品牌海报，系列跳过。新海报保存成功后才替换旧候选图。
- 创作风格保留机车服，移除运动服、赛车服、芭蕾舞服和职业西装。旧任务需要重新生图时使用可用的风格，现有海报和已缓存的原图不变。
- 在「部分失败」或「已失败」的详情点「重试失败项」或「重新执行」。记录沿用原编号，保留调用记录、关联影片和已成功的结果。列表和详情会显示重试次数。仅做海报的失败任务可在列表点「重试」。
- 失败详情里的「再次完善」也在原记录处理。「重新查询完整资料」会重新查资料，「重新制作海报」会重新制作候选海报。普通重试只接着处理未完成的步骤。
- 从档案重新提交同样的任务时，档案、版本、范围和海报选项一致才复用失败记录。历史重复记录保留，可手动删除。
- 自动建档遇到重名时，先核实身份再点「使用已有档案」。确认后立即关联相关影片，保留首次查到的候选资料和海报。详情默认勾选档案中的空缺项，已有值和已有海报可单独选择替换。只有点应用才会写入所选内容。
- 旧版已关联的记录如果仍有候选内容，更新 NAS 后可直接在原记录审核。查询前就遇到重名时，只能对比当时已取得的来源资料。关联和应用都不会调用模型。

列表声明 `batchRetry=true`。`op=batchRetry` 的 `retry` 可取 `missing`、`full`、`poster`。`items` 每条携带记录 ID、版本及原档案标识。重做海报时逐条传 `mode` 和可选的 `style`。每条独立校验状态、版本和目标，返回 `changed` 和 `failures`。旧客户端原有的取消接口仍可用。

详情返回 `retryOptions`，列表和详情返回 `retryCount`。重试携带原任务的 `id` 和 `version`，完整重查使用 `op=retry, full=true`，单独重制用 `op=poster`。在已关联的手动审核任务中可随重试提交编辑稿和选择。自动补缺任务改为手动完整查询后等待审核。

身份确认由 `resolve` 校验真实演员 ID 和来源绑定。关联后记录标记 `linkedExisting`，用现有档案及其字段版本作为比较基线。成功与部分失败分别进入 `ready` 和 `partial`，复用单条和批量应用协议。查看旧记录只在内存恢复预览，不批量改写历史数据。

## 对已生效的记录再次生成

打开「查看详情」，在「再次完善」菜单中选择操作。点「AI 完善」补缺，点「重新查询完整资料」也会核对已有值，两者都会按当前默认设置制作海报。仅需换图时选「重新制作海报」，可使用真实写真或指定创作风格，不重新查询资料。

新任务使用当前档案，保留原记录及影片关联。完成后先对比再勾选应用，已有海报默认不替换。即使此前是自动建档，再次完善也会等待确认。相同条件下已有进行中的任务或仍适用的待应用结果时会复用。要更换待应用的海报，请在该预览中点「重新制作海报」。

状态筛选支持多选，初次进入默认隐藏「已生效」和「已取消」。点「全部状态」可全选，点「清空选择」后可逐个勾选，点「恢复默认」还原初始筛选。从详情返回时保留筛选。输入姓名后点右侧「搜索」或按回车。AI 设置和新建任务位于标题栏，批量应用和批量重试位于工具栏右侧。从已生效记录提交再次生成后返回全部状态，方便查看新任务。

再次提交沿用 `enqueue` 和已有演员 ID。补缺和完整查询分别使用 `full=false`、`full=true`，仅换图使用 `posterOnly=true`。已生效记录仍保留原始快照，无需迁移。

## 批量审核协议

先更新 NAS 服务，再更新两个客户端。无需迁移或回填旧任务。沿用管理员的 `POST /api/v1/admin/scraping/review` 和 `action=actorAi`。

- `list` 返回 `batchReview=true`，任务摘要包含 `actor`、`version`、`canReview`、`updated`、范围、姓名检索词和结果计数。更新时刻存入任务 JSON，旧任务回退到完成或创建时间。客户端在当前结果集内分页和排序。
- `batchReview` 接收 `items` 数组，每项含任务 `id` 和 `version`。只读返回 `jobs` 中的当前档案、基线、候选、勾选、海报、未查到和冲突字段。身份待确认的任务须先核实，其他自动建档任务部分失败时允许手动选择有效结果建档。部分失败中仍有有效结果的任务和仅换海报的任务可审核。
- `batchApply` 必须逐条给出任务 ID、版本、对应的档案 ID 和非空的 `selected`。可选的 `edits` 只接受本条选中资料的修改。海报用 `photoAssetId` 勾选，实际资源取自服务端任务。新操作独立命名，防止旧服务忽略本次勾选而按旧草稿执行。
- 每个任务单独使用数据库事务。版本、档案 ID、所选字段的基线及修订号、姓名冲突和输入格式均在写入前校验。只要有一项冲突就跳过整条，不保存本次临时勾选。不同任务独立成功或失败。返回 `changed`、`skipped` 姓名列表和含 `id`、`name`、`reason` 的 `failures`。
- 旧 `batch` 支持显式勾选。仅传引用的旧客户端仍按保存的草稿执行。`cancel=true` 可取消等待中、完善中、待确认任务。客户端每批最多发送 100 条，并控制请求小于接口 1 MiB 限制。异常中断请先确认已生效记录。
- `enqueue` 对已有档案允许 `mode=none`，只做资料查询，跳过海报和图片费用。不可与 `posterOnly=true` 同用。自动新建仍需资料和海报都成功。

以下示例只应用第一条的出生地、第二条的海报。

```json
{"action":"actorAi","op":"batchApply","items":[
  {"id":"job-a","actor":"actor-a","version":5,"selected":["birthplace"]},
  {"id":"job-b","actor":"actor-b","version":9,"selected":["photoAssetId"]}
]}
```

## 接口、存储和成本

管理端通过 `POST /api/v1/admin/scraping/review` 提交 `action=actorAi` 和 `op`。设置操作为 settings、models、save、test、trial，任务操作为 enqueue、enqueueCompany、list、detail、move、cancel、retry、poster、draft、apply、resolve、delete、batchDelete、batchRetry、batch、batchReview、batchApply。变更要求带记录版本。原有 saveActor 和 apply 的新建选择支持 `ai=true`。每次提交前由 NAS 核验预览和管理员权限。

启动幂等增建 `actor_ai_jobs`、`actor_ai_movies`、`actor_ai_settings`、`actor_ai_usage`、`actor_ai_renders`、`actor_ai_posters`、`actor_ai_versions` 及相关触发器。任务保存候选、应用选择、快照和步骤，原照片通过已有受管资产引用保留。人物字段不扩充。排队与影片保存共用事务，新建、绑定、关联和完成状态共用另一事务。

串行执行。明确的临时 HTTP 失败最多重试两次。每日上限以美元计，北京时间零点换日，0 表示不限。每次付费请求前按模型和预估用量预留额度，创作每次预留 0.30 美元。服务返回用量后按公开价估算，未取得用量的请求保留未知标记与预留额。单次费用可能超出预估，请结合供应商账单控制实际开支。不会自动改用其他服务。

以下按 2026-12-17 查阅的官方资料列出美元价格，未计入账户折扣。模型调用返回的 Token 用量不等于实际账单。

| 能力 | 实现与费率 |
|---|---|
| [OpenAI 联网检索](https://developers.openai.com/api/docs/guides/tools-web-search) | Responses API 的 web_search。每千次搜索 10 美元，另计检索内容与模型 Token。可返回图片链接，链接不保证可取或身份准确，本版不下载任意模型给出的图片 URL |
| [OpenAI 定价](https://developers.openai.com/api/docs/pricing) | 标准短上下文每百万输入／输出 Token，Luna 为 0.10／0.50，Terra 为 1／5，Astra 6.3 为 8／40。API 和 ChatGPT 订阅分开计费 |
| [OpenAI 图片 API](https://developers.openai.com/api/docs/guides/image-generation) | GPT Image 2.6 Flare 或 Sunburst。每百万文字输入、图片输入、图片输出 Token 分别为 5、8、30 美元。先生成或编辑 1024 × 1536，再由 NAS 排版 |
| [DeepSeek 价格](https://api-docs.deepseek.com/quick_start/pricing/) | Flash 未缓存输入／输出每百万 Token 为 0.15–0.30／0.60–1.20，V4 Pro 为 0.66–1.32／1.98–3.96。按高峰价估算。独立搜索和抓取各每千次成功请求 0.75 美元，本版使用模型内置检索，结果按上下文计费 |
| [DeepSeek 联网与图片](https://api-docs.deepseek.com/guides/web_tools/) | [Responses API](https://api-docs.deepseek.com/guides/responses_api/) 分别使用 Flash 的 deepseek_web_search 和 Pro 的 web_search。Flash 可读图，以图搜图的原站地址仅供展示。未接入 DeepSeek 图片生成或编辑 |

## 本地验证

在项目根目录执行 `dart analyze`、`dart run test/actor_ai_test.dart`、`dart run test/company_ai_test.dart`、`dart run test/review_api_test.dart` 和 `dart run test/review_service_test.dart`。前者队列测试使用模拟外部服务及隔离库。实际本地排版可用 `python3 test/poster_test.py` 和 `dart run test/actor_ai_local_photo_test.dart`，需要 Pillow 和中日韩字体，必要时设 `MUJING_PYTHON` 指向 Python 可执行文件。
