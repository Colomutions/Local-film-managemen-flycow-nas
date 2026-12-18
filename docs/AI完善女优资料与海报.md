# AI 完善女优资料与海报

## 先选使用方式

| 需求 | 在哪里操作 | 需要什么 |
|---|---|---|
| 只把现有照片做成 600 × 900 海报 | 女优管理 → AI 完善旁的菜单 → 仅制作海报 → 使用真实写真 | 一张可用照片。无需任何 API Key |
| 联网补资料并用真实照片排版 | AI 完善女优记录 → AI 设置，保留默认 OpenAI 和真实写真 | 填 OpenAI API Key。DeepSeek 可以留空 |
| 用 DeepSeek 查资料 | 切换联网资料模型并保存 | 填 DeepSeek API Key |
| 额外创作新画面 | 将默认海报改为 AI 创作，或在仅制作海报中选择创作风格 | OpenAI API Key 及相应图片模型权限，单独计费 |

默认文本模型为 `gpt-6-luna`。同一基础地址下，密钥留空保留原配置，删除按钮在保存后生效。请通过可信网络或 HTTPS 连接 NAS，尤其是输入密钥时。手动获取列表或提交设置时，客户端会将新填写的对应密钥发给 NAS。客户端不持久保存密钥。

## 配置 OpenAI 兼容中转

更新 NAS 和客户端后，在「AI 完善女优记录 → AI 设置」填入中转平台提供的基础地址、密钥、文本与图片模型 ID。配置保存在 NAS，Windows 和平板共用。所有请求从飞牛容器发出，无需设置 Windows 或飞牛的 `OPENAI_BASE_URL`、`OPENAI_API_KEY` 或安装 OpenAI SDK。基础地址、模型名与路径请按中转平台的接口文档填写，不要在 URL 中填写密钥。地址必须能从容器访问，容器的 localhost 指容器自身。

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
2. 点「获取模型列表」。NAS 只发一次 GET，不发人物档案或图片，不保存正在编辑的设置。列表只在本次打开设置期间有效，改地址、列表路径或密钥后应重新获取。
3. 输入关键词搜索并选择文本模型。点图片模型输入框右侧的搜索图标，可以从同一份列表选择图片模型。OpenAI 兼容服务返回的 ID 未必包含能力说明，请按实际用途选择。没有列表接口时，可手填模型 ID。DeepSeek 官方只列出幕境已适配的资料模型，图片仍使用 OpenAI 兼容服务。
4. 按需调整「文本推理强度」并点「保存到 NAS」。默认跟随模型，省略强度参数。更高强度可能增加耗时和费用。模型不支持当前档位时会回到默认值。中转别名的可选档位以平台实际支持为准。两端共用保存的配置。

## 诊断失败

「查看记录」会分开显示资料和海报的失败步骤。新任务的拒绝记录包含模型、步骤和 HTTP 状态。HTTP 400 会尽量显示可识别的错误码、参数和排查建议，无法安全识别时只保留通用说明，不显示原始响应。早期记录无法恢复服务商错误详情。查看记录无需重新提交任务。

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

## 新资料的取值规则

核对演员身份后，按已确认来源的顺序取第一组完整三围。专业资料库之间数值不同也保留第一组。已有完整候选时，不再让模型覆盖三围。缺少完整记录时，再由联网检索优先参考可信 AV 专业库，不指定站点。不会把多个来源的单项数字拼成一组。

「出道原因」仅指本人公开陈述的入行动机。AVPeek 和 MDCNG 的出道作品不再作为原因导入。保留原有接口字段 `debutDescription` 和数据库列，无需迁移或重写旧档案。默认补缺不会覆盖已有描述。

新任务在成功查询后返回 `missingFields`。仅制作海报、资料查询出错、补缺时跳过的已有值不会标为缺失。旧任务不回填。客户端把这些项目显示为「没有查到」，不纳入编辑、勾选或批量应用。查看缺失项不触发新的收费请求。

## 日常操作

- 详情点「AI 完善」立即入队。列表可勾选多位或选择本页，跨页保留选择。默认补空缺，菜单里的「重新查询完整资料」也核对非空字段。已有资料和海报仍默认保留。
- 「网络新增演员」按中文、日文或罗马字查找，核对站点身份和别名后，启用「AI 完善后自动建档」。显示名必填。若在影片审核中选择新建，只有最终应用该片才提交任务。切换来源或取消预览都不建档。选择已有档案只做关联。不开启 AI 时沿用原流程。
- 记录页显示 NAS 队列，可搜索、按状态筛选、设为下一位、上移、下移、中断或重试。重排只影响等待项。设备关闭后 NAS 继续处理。两站有共同的已确认来源编号时，多片复用同一新建任务，成功后追加关联。仅有同名不会合并。遇到重复绑定须核对档案。
- 已有档案打开「对比并应用」，可编辑候选并逐项勾选，海报独立选择。身材输入一个字母，三围填三组数字。保存选择后可跨端继续或批量应用。批量操作只处理当前筛选中已选且状态、版本相符的项目。出现冲突时取消该字段或重新查询。撤销只恢复本次写入后未再更改的字段。撤销自动新建会移除本次建立的关联，如无后续编辑和其他关联则归档新档案，保留可恢复性。
- 部分失败时可看成功结果，重试保留已完成步骤。自动建档只有资料和海报都成功才会写入。失败或取消不会回滚影片其他字段。外部请求中断后可能仍计费，NAS 不接受迟到结果。若服务重启时未取得明确结果，核对账单再重试。
- 真实写真来自已核实来源或当前档案的照片。单独制作不重跑人物搜索。缺少照片时可先手动上传，再从详情重新发起。NAS 尽可能保留面部，左上竖排名及小号罗马字，缺少罗马字时仅排姓名。未检出面部时使用固定构图，预览时请检查裁剪。不会抠图、换装或另存无字写真。AI 创作有参考照时会上传到 OpenAI 编辑，没有时按文字生成，外貌可能不同，服务商也可能拒绝请求。

## 对已生效的记录再次生成

在记录列表或「查看记录」中直接选择操作，无需撤销。点「AI 完善」补缺，点「重新查询完整资料」也会核对已有值，两者都会按当前默认设置制作海报。仅需换图时选「重新制作海报」，可使用真实写真或指定创作风格，不重新查询资料。

新任务使用当前档案，保留原记录及影片关联。完成后先对比再勾选应用，已有海报默认不替换。即使此前是自动建档，再次完善也会等待确认。相同条件下已有进行中的任务或仍适用的待应用结果时会复用。要更换待应用的海报，请在该预览中点「重新制作海报」。撤销仍只恢复对应记录写入且后来未被修改的字段。原本没有别名时也可撤销。

用状态下拉框查看各状态数量和筛选记录。输入姓名后点右侧「搜索」或按回车。批量应用、批量取消和 AI 设置在工具栏右侧，窄屏时移到下一行。提交再次生成后返回全部状态，方便查看新任务。

再次提交沿用 `enqueue` 和已有演员 ID。补缺和完整查询分别使用 `full=false`、`full=true`，仅换图使用 `posterOnly=true`。已生效记录仍保留原始快照，已有快照中的空别名会在撤销时还原为空列表，无需迁移。

## 接口、存储和成本

管理端通过 `POST /api/v1/admin/scraping/review` 提交 `action=actorAi` 和 `op`。设置操作为 settings、models、save、test、trial，任务操作为 enqueue、list、detail、move、cancel、retry、poster、draft、apply、resolve、undo、batch。变更要求带记录版本。原有 saveActor 和 apply 的新建选择支持 `ai=true`。每次提交前由 NAS 核验预览和管理员权限。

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

在项目根目录执行 `dart analyze`、`dart run test/actor_ai_test.dart`、`dart run test/review_api_test.dart` 和 `dart run test/review_service_test.dart`。前者队列测试使用模拟外部服务及隔离库。实际本地排版可用 `python3 test/poster_test.py` 和 `dart run test/actor_ai_local_photo_test.dart`，需要 Pillow 和中日韩字体，必要时设 `MUJING_PYTHON` 指向 Python 可执行文件。
