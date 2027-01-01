# xread-koplugin 代码流程审查清单

> 版本：v4（2026-12-30）
> 适用范围：KOReader 插件 `xread.koplugin` 全量源码（小说、漫画、书架、首页、缓存、同步、设置、更新、诊断）。
> 使用方式：每次版本发布前、较大改动后、或收到真机问题反馈后，按本文逐项审查并在审查记录中留下结论与证据。
> 版本演进：v2 为 11 个流程域；v3 平铺扩至 26 个流程域；v4 按「用户主链路 → 界面体验 → 内容资源 → 数据网络 → 运行时 → 工程保障」重组为 **6 大流程域、23 个审查子域**，合并重复检查并保留 v3 全量条目映射（见第三节总览表）。

## 一、审查原则与分级

### 1. 审查方法
1. **先跑静态门禁**：Lua 语法、`tools/lint_xread.py`、`tests/baseline.json` 行数/依赖边/结构约束。
2. **按 6 大流程域走主链路**：每个子域按「入口 → 状态变更 → 持久化/网络 → UI 反馈 → 收口/清理 → 异常分支」六段追踪；跨端/跨进程流程额外检查身份、代次与作用域。
3. **再做定向验证**：优先补纯 Lua 单测与静态契约；高风险改动跑模拟器定向用例；全量回归按可续跑方式执行（`tests/run_all.sh --resume`）。
4. **结论必须有证据**：文件路径 + 函数/行号、复现步骤或日志、测试用例编号或截图；不能只写「看起来没问题」。

### 2. 缺陷分级
| 级别 | 定义 | 处理要求 |
|---|---|---|
| P0 | 数据丢失/损坏、账号凭据泄露、插件无法启动、主流程不可用 | 阻断发布，立即修复并补回归 |
| P1 | 常见路径行为错误、进度错乱、缓存/登录隔离失效、明显耗电或卡顿 | 当版修复，补测试或明确遗留单 |
| P2 | 边界场景体验问题、非关键提示/样式、可维护性问题 | 排期处理，记录在遗留清单 |

### 3. 审查结论格式
- 结论：通过 / 有条件通过 / 不通过。
- 必填字段：流程域 / 子域、检查项、结果（PASS/FAIL/N/A）、证据（文件/函数/日志/用例）、备注（是否遗留、负责人、计划版本）。

## 二、跨模块通用红线（不变量）

以下不变量在所有流程域中都要成立；任一违反按 P0/P1 处理。

- **I1 生命周期作用域**：Timer、Poll、Subproc、AsyncHttp、next_tick 必须显式传 scope；视图/弹窗/会话关闭后不得再执行回调或写共享状态。并发等待队列的每个等待方要有独立 scope 清理，底层共享任务使用独立任务 scope。
- **I2 代次校验**：开书（`_open_gen`/`_open_generation`）、章节缓存、登录（`_login_seq`）、连接（`_conn_seq`）、账号（`_auth_seq`）、探活与首页刷新均需校验代次；迟到回调不得覆盖新状态，也不能关闭新任务/新弹框。
- **I3 子进程收口**：fork/子进程必须有超时、退出检测（不能只等进度文件）、回收（`reapSubProcess` 或等价逻辑）、临时文件清理；异常退出必须给用户可见失败反馈；跨 fork 的失败退避必须回写父进程或落盘共享。
- **I4 缓存身份隔离**：书架、章节缓存、封面、漫画包、云进度、导出文件必须按账号/地址/书籍身份隔离；切号或改地址后旧身份缓存不可继续可读。
- **I5 时间统一口径**：秒/毫秒统一走 `XUtil.toMillis/toSeconds/formatReadingTime`（经 `LocalUtil` 透传）；业务层禁止各自换算或直调 `os.date`；`os.date` 只接受秒，比较进度时间戳前确认单位一致。
- **I6 原子写入**：用户数据、章节正文、元数据、书架快照等写入必须先写临时文件再原子替换；失败不能截断旧文件，且先写成功再更新内存会话状态。
- **I7 主线程节流**：文件遍历、图片解码、大段文本处理、网络等待不得阻塞主线程；长循环必须分片或交给子进程。
- **I8 刷新契约**：局部刷新只覆盖变化区域；需要 full 清底时明确触发条件与取消路径，禁止延迟回调在页面切换后误刷；停止一类重试不得按前缀误杀其他刷新/下载定时器。
- **I9 交互反馈**：点击后立即有视觉/文字反馈；失败必须给出可理解原因与下一步动作；防连点不能吞掉合法快速操作；整行/整按钮选中态样式统一。
- **I10 状态快照可比较**：首页/书架/目录等缓存视图必须保存足以判断变化的签名（URL、章节、时间戳、章节数、派生章号），不能只比较首项 URL。
- **I11 权限与隐私**：密码、token、cookie、地址凭据不得写入普通日志或诊断包明文；诊断导出前必须脱敏。
- **I12 失败可恢复**：失败路径必须回滚临时状态（开书标记、弹窗、缓存锁、任务锁），不能留下永久「进行中」。
- **I13 派生字段一致**：进度更新（本地/服务端/同步合并）必须同步维护 `durChapterIndex`、`durChapterTime`、`durChapterNo`、`durChapterNoAt`、`chapterTotalNo` 等派生字段，或明确清空防止错配。

## 三、流程领域总览与 v3 映射

| 流程域 | 审查子域 | 对应 v3 旧域 |
|---|---|---|
| A 阅读主链路 | 1.1 开书/关书与阅读状态；1.2 小说与漫画开关书、缓存、目录、翻页；1.3 正文解析、渲染、排版与编码；1.4 异常与降级流程 | 1、2、11、18 |
| B 界面反馈与显示体验 | 2.1 按钮、弹窗与设置反馈；2.2 防连点与点击灵敏度；2.3 主线程与页面卡顿；2.4 正文/跨章翻页与刷新；2.5 KPW3 耗电、设备适配与宿主兼容 | 3、4、5、6、7、23 |
| C 内容资源、缓存与存储 | 3.1 文件与存储安全；3.2 缓存生命周期与隔离；3.3 图片、封面与漫画资源 | 14、15、19 |
| D 数据同步、账号与网络 | 4.1 书架排序、进度同步与多端冲突；4.2 账号登录与鉴权隔离；4.3 后端联通与探活重连；4.4 网络请求与安全隐私 | 8、9、10、16、17、24 |
| E 运行时生命周期与运维支持 | 5.1 生命周期与并发作用域；5.2 子进程与后台任务；5.3 配置与设置迁移；5.4 日志、诊断包与通知 | 12、13、21、22 |
| F 更新发布与工程保障 | 6.1 更新与发布流程；6.2 测试与回归契约；6.3 可维护性与代码边界 | 20、25、26 |

> 划分原则：A 管「用户能否正确读完」，B 管「用户看到的响应与显示」，C 管「磁盘上的内容是否可信」，D 管「跨设备/跨账号的数据流」，E 管「进程与运行时是否收得住」，F 管「改完能否安全发出去」。审查时先 A/B 走主流程，再 C/D 查数据，最后 E/F 查收口与交付。

## 四、流程域逐项清单

### A. 阅读主链路

#### 1.1 开书/关书与阅读状态
- 首页、书架、文件管理器、继续阅读、通知/外部跳转是否统一走同一打开链路，正确置位 `_opening_book`、`open_path`、`_open_gen`。
- 打开成功/失败/取消三条路径是否清理 loading、锁、scope、临时文件；失败回滚 `txt_path`、`doc_first/doc_last`、`is_comic`、`comic_layout`。
- 关书/返回书架/退出插件是否释放阅读 scope、停止预取/轮询、关闭弹窗、保存进度；重复关闭幂等。
- 快速连续打开两本书时，旧开书回调是否因代次过期被丢弃，不污染新书；旧书登录/封面/预取任务是否按代次或 scope 取消。
- 阅读状态（当前章、页码、进度时间、阅读时长）在切章、翻页、退出时是否及时写回本地/云端，是否存在覆盖新值的迟到写入。

#### 1.2 小说与漫画开关书、缓存、目录、翻页
- 小说/漫画判定统一走 `LocalUtil.isComic`；手动「按小说/按漫画打开」标记可逆，旧 `.cbz` 不抢回手动小说。
- 漫画包（`.cbz`/分话包）下载、解压/打包、坏包校验、清理、失效重建是否成对；切回小说后旧漫画预取/包是否取消并清理。
- 章节缓存键包含书籍身份与章节号；缓存缺失、损坏、半截文件时自动重试并给反馈，不静默空页；空目录/卷标题节点跳过逻辑正确。
- 目录加载、目录跳转、当前章高亮、跨章翻页、章内相对页恢复一致；目录标题重复/缺失/特殊字符/中文数字/全角数字能正确匹配，章号口径统一走 `ChapterNo`。
- 跨章预取去重、限流、可取消；预取失败不阻塞当前章阅读；后台目录预取失败退避必须回写父进程并在 TTL 内真正跳过。
- 翻页快捷键/点击区域/滑动方向在小说与漫画下正确；漫画单页/双页/横向布局切换后页码重算。

#### 1.3 正文解析、渲染、排版与编码
- 章节文本编码识别与解码可靠；`utf-8/GBK` 乱码、BOM、控制字符有处理。
- HTML/XML 按 KOReader 渲染能力安全处理，避免未闭合标签、脚本/样式、超长属性破坏排版；正文提取过滤导航/广告噪声。
- 标题清洗、目录识别、重复标题、无目录书、离线书、空章节、占位章节正确降级；漫画占位文本不会被当正文缓存。
- 简繁转换只作用于正文并保留 HTML 结构；转换失败不破坏当前文件；先原子写成功再更新 `doc_first/doc_last/txt_size`，转换后停留在当前章相对页。
- 超长章节、超大书籍分页/渲染可控；字体/行距/边距/缩进设置即时生效且不丢进度（默认保留合理段落缩进）。
- 特殊字符、emoji、竖排/日文/英文混合内容在阅读页与目录中显示正常。
- 时间戳单位统一走工具函数，不出现秒/毫秒混用导致日期错乱。

#### 1.4 异常与降级流程
- 所有用户操作入口都有失败提示；异常被 `Err.safe`/`guard` 收口并记录可定位错误号。
- 网络异常、文件不存在、磁盘满、权限不足、损坏缓存、损坏图片、解析失败走可恢复路径。
- 取消/中断（返回、关闭弹窗、杀进程、切环境）释放锁、临时文件、进度框，不留下「进行中」状态；等待队列全部 resolve 或清理。
- 失败后再次重试正常；失败消息包含可操作建议，不出现空白或内部堆栈。
- 未捕获异常不会导致插件整体退出或主界面黑屏；关键路径有保护与降级。

### B. 界面反馈与显示体验

#### 2.1 按钮、弹窗与设置反馈
- 每个按钮有按下态/禁用态/完成反馈；危险操作（删除、清理缓存、切号、退出登录）二次确认。
- 弹窗栈只保留当前有效弹层，重开前关闭旧弹窗；关闭/返回/点击外部清理 owner 引用，避免叠旧弹窗或内存泄漏；等待卡与结果卡顺序正确，不互相遮挡。
- 设置项修改后即时生效或明确提示「重启/重开本书生效」；不得出现开关显示变了但行为未变。
- 设置页完整显示、无截断/无滚动条（按墨水屏小屏最坏分组验证）；长文本/多语言文案不截断或溢出按钮。
- 设置保存/读取失败、默认值缺失有兜底，不崩溃或悄悄回退到错误值。
- 返回首页后标题栏、连接状态、账号状态、书架刷新入口同步更新。

#### 2.2 防连点与点击灵敏度
- 按钮/列表行有合适的防抖时间窗；防抖按控件/动作隔离，不吞掉用户连续翻页或连续调设置。
- 防连点期间仍有视觉按压反馈；重复点击幂等（不重复开书、重复下载、重复提交登录）。
- 快速返回/重进页面后防抖状态重置，旧 timer 被取消，避免新页面首次点击失效。
- 点击区域覆盖整行/整按钮，边缘不误触相邻控件；系统管理列表（缓存管理/维护管理/插件管理/关于本机）与「检查更新」等行点击后整行呈统一黑底白字选中态，不出现仅文字/局部变色。
- 墨水屏（尤其 KPW3）不因延迟刷新造成「点了没反应」错觉，必要时先给局部反馈。

#### 2.3 主线程与页面卡顿
- 主线程避免同步网络请求、大文件读写、全量目录扫描、逐条 SQLite/JSON 解析、图片逐张解码。
- 首页构建、书架渲染、目录展开、图片加载有分片/异步/缓存；耗时通过 `Perf.seg` 或日志可观测。
- 大书架（数百/千本）、超长章节（数万字）、大量缓存条目下仍可在可接受时间内响应点击。
- 循环内避免频繁 `Repaint`/`update`/创建 table/字符串拼接导致卡顿；有合并刷新。
- 卡顿修复不引入额外常驻 timer 或后台轮询，避免反过来增加空闲耗电。

#### 2.4 正文/跨章翻页与刷新
- 翻页刷新模式按设备/日夜/区域选择；局部刷新区域只覆盖变化区域。
- 跨章时不因重建文档、切缓存文件、更新目录导致整页 full 刷新或连续两次刷新。
- 延迟 full 清底/延迟补刷绑定页面生命周期，返回首页或切章后可取消；禁止固定延时触发旧页面刷新。
- 日间/夜间模式切换、行距字体调整、简繁切换后的重绘一次完成，避免中间闪白/闪黑；页面返回首页后的延迟残影/闪动需专项验证。
- 残影处理采用低频清底或局部刷新，不在每次翻页强制 full（参见 KPW3 夜间经验）。
- 刷新契约有静态断言或模拟器截图对比，防止回退。

#### 2.5 KPW3 耗电、设备适配与宿主兼容
- 空闲时无高频 timer/poll/重绘；首页、阅读页、弹窗关闭后停止所有后台轮询。
- 轮询间隔合理（避免 100ms 级空转）；网络保活、订阅、预取、封面重试有退避和上限，失败退避实际生效。
- 墨水屏刷新避免无意义 full 与重复刷新；夜间模式不得自动按页 full。
- 子进程及时回收，异常退出有检测，避免僵尸进程或空等循环。
- 日志限制大小与轮转，诊断模式关闭后停止高频日志。
- 电量相关改动记录实测或至少给出静态计数证明（timer 数量、刷新次数、轮询间隔）。
- 仅使用当前支持的 KOReader API；跨版本调用有能力检测与降级（`ui.toc`、`document`、`UIManager`、`Trapper`）。
- 插件加载/卸载/重载清理全局变量、hook、菜单项、事件监听；重复加载不叠加；文件管理器与 ReaderUI 两个宿主场景都能正常进入首页/阅读/设置。
- 设备适配：不同分辨率、DPI、墨水屏灰阶、低内存设备、旧内核下布局与刷新策略正确；低内存时释放大缓存/降低预取/避免 OOM。
- gettext 文案完整，不硬编码中文在非中文环境或截断。

### C. 内容资源、缓存与存储

#### 3.1 文件与存储安全
- 关键写入（章节正文、缓存元数据、书架、配置、导出文件）原子写入并处理失败。
- 路径拼接防路径穿越与非法字符；书名/章节名作为文件名时清洗、截断、避免冲突。
- 删除/清理操作只作用于插件缓存目录，不误删用户书库、设置或其他插件文件。
- 磁盘满、只读文件系统、权限不足、文件被占用时保留旧文件并提示用户。
- 临时文件/半截文件启动时可识别并清理，避免读到损坏内容。
- 导出/诊断包写入失败时清理临时文件并反馈，不留下空壳文件。

#### 3.2 缓存生命周期与隔离
- 章节缓存、封面缓存、漫画包、云进度、简介缓存、诊断缓存有明确 TTL/容量上限/淘汰策略。
- 缓存键包含账号/地址/书籍身份/章节号/布局等必要维度；切号、改地址、删除书籍后清理。
- 缓存命中/失效/损坏/版本升级（格式变化）时有迁移或重建策略，旧缓存不导致新版本崩溃。
- 缓存清理（单本/全部/管理页）同步清理索引、内存缓存、子进程状态；清理后页面立即反映。
- 封面/图片缓存失败重试有上限与退避；停止重试只取消自身任务，不误杀普通封面队列/在途下载，也不因误杀导致 `markFailed` 3 分钟冷却。
- 多实例共享缓存目录时有并发写保护与原子替换；fork 子进程结果、失败标记、退避时间能被父进程可见。

#### 3.3 图片、封面与漫画资源
- 封面/漫画图片下载、缓存、解码、缩放按后台/分片执行，内存峰值可控。
- 图片损坏、格式不支持、尺寸异常、空文件、超时下载显示占位图并重试/跳过，不阻塞整页。
- 图片缓存键与书籍身份绑定；换封面、删书、切号后旧封面不残留；封面重试有停止条件且停止不误杀正常任务。
- 漫画图片顺序、分辨率适配、双页拼接、裁边、缩放、翻页方向正确。
- 壁纸/锁屏/封面同步等外部图片写入校验路径和权限，失败有提示且不覆盖用户自定义图片。
- 图片请求避免把本地绝对路径或凭据写入日志/URL；封面重试不因并发/账号切换写回旧书架。

### D. 数据同步、账号与网络

#### 4.1 书架排序、进度同步与多端冲突
- 打开一本书后返回首页/书架，首项 Hero 与当前页书架进度刷新；同一本书仍在首项时比较完整进度签名（章、时间、章号、总章数），不能只比较 URL。
- 排序规则（最近阅读、更新时间、手动排序等）变更后当前页、总页数、分页切片正确；删除/新增后页码越界回退。
- 本地进度与云端进度冲突判定：双方有时间戳按时间；本地有云端无按本地；本地无时间戳而云端有时间戳不得用本地更大章号覆盖云端；双方都无才比章号；同时间戳按章号。
- 同步失败/超时/取消不污染本地进度、不误标已同步；重试幂等；同一操作重放不重复加分、改序或产生重复记录。
- 进度写回本地缓存（`meta_cache:getShelf()` 等）后，首页快照、Hero、书架卡片拿到同一份最新数据。
- 服务端进度 `applyServerProgress` 与本地写回都同步维护派生章号字段（`durChapterNo`、`durChapterNoAt`、`chapterTotalNo`、`totalChapterNum`），目录不可用时清空旧派生字段防错配。
- 删除书籍/清缓存后云端或本地残留同步时被纠正，不把已删除书籍重新写回；并发修改同一本书进度时符合最后写入策略并有代次防乱序。
- 统计类数据（阅读时长、周统计、累计阅读）在异常退出/跨天/时区变化时正确，秒/毫秒口径统一。

#### 4.2 账号登录与鉴权隔离
- 登录流程（输入、保存、提交、失败、取消、登出）串行化，重复点击合并或防连点；等待方各自收到明确结果。
- 并发调用 `ensureLoginAsync` 时：每个等待方独立 scope 清理与 `on_cancel`，首个调用方关闭只移除自身，不取消其他等待方；底层登录任务使用独立任务 scope，取消/完成统一收口，不覆盖其他等待方回调。
- 登录成功/失败/取消清理临时 token、cookie、密码错误提示；密码错误与网络错误分开提示；401 自动重登有次数上限，避免死循环。
- 切账号/改地址时 `_auth_seq` 递增，旧账号在途请求/云进度/书架缓存失效；登录失败时旧账号书架是否清理，不能继续可读。
- token 失效/401 自动重登或引导登录，避免并发多次刷新 token 或重复弹登录框；token 刷新失败清理会话。
- 账号状态持久化/恢复校验字段完整性；退出登录清理本地凭据与账号相关缓存；多实例/多页面共享同一登录状态，通过共享服务同步。
- 账号登录成功后只回写当前代次/当前地址的 token，旧代次结果丢弃。

#### 4.3 后端联通与探活重连
- 地址校验、探活、超时、失败冷却按地址与连接代次隔离；旧地址/旧账号的探活回调不能改新连接状态，也不能关闭新连接的等待提示卡。
- 断网、后端 5xx、DNS 失败、地址格式错误区分提示；恢复后自动解除冷却并刷新状态栏。
- 请求有超时与取消；页面关闭/切号/退出插件后在途请求取消或忽略回调。
- SSE/长连接/轮询有断线重连退避与最大重试；重复连接去重。
- 后端地址/端口变更后重建 client、清旧 token、清旧账号缓存并提示重新登录。
- 本地离线模式正确工作，不因探活失败反复弹错或阻塞阅读；`withBackend` 探活成功/失败回调只对当前地址与连接代次生效。

#### 4.4 网络请求与安全隐私
- 所有 HTTP/HTTPS 请求设置连接/读取超时，支持取消；不在主线程同步等待。
- 重试策略区分可重试错误（网络/5xx/429）与不可重试错误（401/403/参数错误）；重试有退避与上限；401 避免并发刷新 token。
- 请求头/日志/错误信息避免泄露 token、密码、cookie、完整敏感 URL 参数。
- 后端地址只允许合法协议/格式；自定义地址请求防重定向到非预期主机（如适用）。
- 服务端返回结构异常/超大响应/非 JSON 时安全降级，不崩溃不阻塞。
- 账号密码/token 只保存在受控配置中，不以明文出现在日志、诊断包、崩溃信息、导出文件；网络请求使用用户配置地址并避免不必要的外部请求。
- 对下载/导入的书籍、封面、漫画包、更新包做大小/格式/路径校验，防路径穿越、zip bomb、磁盘耗尽。
- 用户输入（地址、书名、搜索词、目录标题）进入 UI/文件名/请求前转义或校验；第三方脚本调用限制参数注入风险（命令行拼接、路径空格/特殊字符）。

### E. 运行时生命周期与运维支持

#### 5.1 生命周期与并发作用域
- 页面/弹窗/会话创建的 Timer、Poll、Subproc、AsyncHttp、next_tick 全部绑定正确 scope（app/home/reader/panel）；作用域覆盖到嵌套 task scope。
- scope 关闭/视图销毁时所有注册 cleanup 执行且幂等；`_miu_closed`、`_closed` 等窗口身份仅用于窗口关闭判断，不替代 scope。
- 并发任务（开书、预取、缓存、同步、封面、简介补全、登录）有 owner/代次/取消令牌，避免旧任务写新状态。
- 回调进入时先检查代次与 scope 存活；等待队列（waiters/pending）在取消/超时/关闭时全部 resolve 或清理；每个等待方独立清理。
- 共享状态（`SHARED.session`、`SHARED.services`、runtime）更新集中、可追踪，避免多模块各自缓存副本导致不一致。
- 防重入：弹窗内触发刷新、刷新触发弹窗、关书回调再次开书；必要时加 in-flight 标记。

#### 5.2 子进程与后台任务
- 子进程启动有失败处理、pid 记录、日志标记、超时上限；接入统一回收与临时文件清理。
- 轮询循环同时检查：进度文件 `state=end`、结果文件、子进程是否退出（`isSubProcessDone(pid,false)`）、用户取消、总超时。
- 子进程异常退出（OOM/崩溃/信号杀死）立刻收敛并给失败提示，而不是等满 deadline；整本缓存、整书下载/导出循环同样检测子进程退出。
- 结束时区分用户取消、正常完成、超时、异常退出，分别走对应提示与清理。
- 临时进度/结果/错误文件用后删除；并发启动同名任务用唯一路径或互斥。
- fork 退避/节流实际生效，不能在失败后立即无条件重启形成风暴；fork 内更新的退避/结果标记必须落盘或由父进程在回收时同步回共享状态。

#### 5.3 配置与设置迁移
- 设置 key 新增/改名/删除兼容旧配置；默认值在缺失、类型错误时安全回退。
- 设置读写走统一封装（settings_log），避免直接写文件导致与宿主设置不同步。
- 导入/导出/重置设置完整覆盖所有模块并校验合法性；重置后界面与运行态同步刷新。
- 多设备/多账号配置隔离，切号不会把 A 账号设置带到 B 账号（除全局设备设置外）。
- 配置变更触发重启/重载时提示明确，且不重复触发或丢失未保存项；设置面板关闭保存只按真实基线判断是否变更。

#### 5.4 日志、诊断包与通知
- 日志级别合理，release 模式无高频调试输出；日志文件有轮转/大小上限。
- 诊断包包含必要版本、运行时版本、设备信息、关键事件，又不包含密码/token/cookie/敏感地址凭据。
- 诊断包导出失败（网络/权限/磁盘）清理临时文件并给明确提示；上传失败可本地留存或重试。
- Toast/错误卡/置顶提示区分轻重：短提示不遮挡操作，严重失败可停留并可关闭；同一错误不刷屏。
- 自动测试/诊断日志开关不影响正常阅读流程，关闭后所有钩子停止。
- 用户可复制错误信息足够定位问题且不含内部敏感标识。

### F. 更新发布与工程保障

#### 6.1 更新与发布流程
- 检查更新区分网络失败/无更新/有新版本；失败不误报「已是最新」也不阻塞启动。
- 更新包下载校验大小/哈希/文件完整性；下载中断可续或可重试，临时包不残留在插件目录。
- 安装更新校验包结构与版本，失败保留旧版本并可启动；安装成功提示重启/热更新步骤。
- 版本号、README、发布说明、测试用例索引、baseline、归档 filelist 同步递增。
- 发布包（tar.gz/zip/md5/filelist）内容完整、路径正确、无临时文件与密钥；NAS 与飞书 `koplugin` 归档回拉校验 MD5 一致。
- 回滚方案明确；更新后首次启动的迁移/清理逻辑幂等。

#### 6.2 测试与回归契约
- 修复配套新增/更新测试：静态契约断言关键代码路径，纯 Lua 单测覆盖纯逻辑（同步冲突、时间单位、签名比较、等待队列等）。
- 全量回归必须可续跑：逐用例落盘结果、重跑跳过已 PASS、用例异常中断后可直接再启动（`tests/run_all.sh --resume`）。
- 测试用例索引 `tests/CASE_INDEX.md` 与 `tests/baseline.json` 同步更新；行数/依赖边上限调整需有原因且只按真实需要微调。
- 静态契约避免过度依赖易变字符串导致误报；优先断言行为/关键不变量；重构后同步更新切片起点。
- 测试在 WSL 环境可重复执行、无外部网络依赖（或明确标记手工/离线）。
- 修复提交前至少跑 lint + 相关定向用例；发布前记录测试结果与未跑项原因。

#### 6.3 可维护性与代码边界
- 模块职责清晰：首页、阅读、缓存、网络、UI、数据层不互相反向依赖形成环。
- 大文件拆分后保留必要入口，生产代码总量与单文件行数在 baseline 上限内；单函数不超过 lint 长函数阈值。
- 新增全局/共享状态登记或通过 get/set 协议访问，不绕过 SHARED/services；新增依赖优先注入（如 `LocalUtil`）而非新增内部 require 边。
- 新增 require 保持依赖方向正确（避免 `home_screen`/`home_view`/`local_util` 循环依赖），依赖边数不超棘轮上限。
- 错误码、日志 tag、注释与行为一致；修复历史注释说明「为什么」而非仅记录「改了什么」。
- 临时兼容层/旧路径按版本计划清理，不长期保留双实现。

## 五、发布前审查执行顺序

1. `cd xread.koplugin && python3 tools/lint_xread.py` 通过，`tests/baseline.json` 无未解释的超限（含单函数行数 < 700）。
2. Lua 语法检查全部通过；依赖边/环检查通过。
3. 按 A→B→C→D→E→F 逐子域对照清单，填写 PASS/FAIL/N/A 与证据。
4. 涉及纯逻辑的修复补纯 Lua 单测；涉及 UI/刷新/生命周期的补静态契约或模拟器用例。
5. 版本号、README 版本历史、CASE_INDEX、发布说明、归档 filelist 同步。
6. 构建 tar.gz/zip/md5/filelist，上传 NAS 与飞书 `koplugin` 归档并回拉校验 MD5。
7. 部署运行时插件后复跑语法/打包一致性用例；git 提交前检查 diff 只包含预期文件，未跟踪临时文件与密钥不入库。

## 六、审查记录（v4 初始化）

- 2026-12-30：完成审查问题 1-7 修复并发布 v0.8.147（首页同首书进度签名、简繁原子写与相对页、整本缓存/下载子进程退出检测、Hero 毫秒归一化、云进度账号代次隔离、切号失败清旧书架、无时间戳不覆盖云端）。
- 2026-12-30：完成审查问题 8-15 修复：并发登录等待方独立 scope/取消回调与独立登录任务 scope；目录预取 fork 失败标记回写父进程退避；`withBackend` 探活校验地址/连接代次与提示框归属；停止封面重试只取消自身 timer 不误杀普通封面下载；`applyServerProgress` 同步派生章号字段；简繁原子写与导出退出检测保留回归；时间工具统一到 `XUtil.toMillis/toSeconds/formatReadingTime` 并移除业务层直调 `os.date`。
- 2026-12-30：将 v3 平铺 26 个流程域重组为 v4 的 6 大流程域 / 23 个审查子域，保留全部旧条目映射并补充本轮回归约束。
- 2026-12-31：完成 v0.8.155 之后第三轮静态流程审查并按建议修复（未发布）：①更新包边界：`applyLocalPackage` 改为临时文件+原子替换、写失败保留源包，修复失败时删源造成的数据丢失；`applyPackage` 更新包落盘改 `.part`+rename；`installArchive` 增加 5000 条目/单文件 4MB/总解压 64MB 上限；`packages.txt` 校验旧包名并原子覆盖（6.1/4.4/I6）。②书架管理：`showShelfManage`/删除/移动分组回调绑定 home scope 并在关闭后不再弹窗或启动任务；移动分组成功后拉取新书架合并本地缓存并 toast 提示（5.2/3.1）。③章节缓存：`has` 与 `get` 统一按剥头后正文字节数判定；`get` 遇无头/错头/短片/错片删除自愈；`put` rename 失败改为删旧片+完整 tmp 改名，不再截断最终文件（3.2/I6）。④临时文件：`Subproc.watch` 支持 `extra_paths`，`client_task`/更新安装/整本导出/整本缓存 scope 关闭时一并清理 `.prog/.tmp/.progress/.exportres/.err` 临时文件（5.2）。⑤缓存管理面板关闭后异步占用统计回调不再写入/标脏已关闭弹窗（5.2）。已通过 `lint_xread.py`、全部修改文件 Lua 语法检查与定向用例（375/333/183/345/347/299/300/362/367/374/357/335/306/237/48/264/269/280/298/292/294/78/93/58/09_syntax 等均 PASS，基线 prod_lines=43002/ceiling=43025、updater_package_lines_max=536）。遗留未本轮处理（低风险记录）：`cover_cache.storeFromData` 写 PNG 仍直接落最终路径；`local_util.writeComicMark` 小标记非原子写；更新包下载体在内存内先下载再校验 manifest 大小；`recoverInterruptedInstall` 读取的 journal 路径仍基于内部文件信任；缓存管理旧面板关闭后 `_cache_usage_snapshot` 仍会更新但不再刷新 UI。
- 2026-12-31：完成第四轮审查遗留项修复（与第三轮合并发布）：①封面缓存 `storeFromData` 改为同目录 `.tmp` 写 PNG 与 `.bb8` 后 `os.rename` 原子替换，校验临时 PNG 非空并清理失败临时文件（3.2/I6）。②漫画标记 `writeComicMark` 复用 `writeAtomicFile` 原子写，前置声明并改为赋值定义避免重复定义（I6）。③更新下载 `httpGetRaw` 改流式自定义 sink，超过阈值即中断并返回「响应超过上限」；`httpFetchVia/httpFetch` 新增 `max_bytes` 参数，`applyPackage` 整包按 `manifest.package_size`（上限 64MB）限额、`.md5` 限额 4KB（6.1/I6）。④`recoverInterruptedInstall` 校验 journal 的 `plugin_root` 等于当前 `self.plugin_root`、`backup_dir` 等于 `root/<base>.bak` 且 `base` 文件名合法；非法 journal 仅告警并删除，不执行任何恢复写删（6.1）。⑤缓存面板 `applyUsage` 在 `panel_closed` 时直接返回，关闭后不再写占用快照（5.2）。新增 TC-376，更新 baseline（prod_lines=43053/ceiling=43076、updater_package_lines_max=550），lint、Lua 语法与定向用例（376/375/374/367/333/300/237/183/360/362）全部 PASS。
- 2026-12-31：完成第五轮静态流程审查并按建议修复（v0.8.157）：①网络响应上限：`cover_cache.fetch` 12MB、`async_http` 子进程/同步兜底 16MB、`client_http` GET/POST 16MB、`net/api` GET/POST 16MB、`cacheBookSSE` 总 32MB/单事件 1MB；`downloadImage` 超限错误优先级修正；壁纸同步列表/图片/MD5 4MB/32MB/4KB；删除 `cover_cache.writeRawFile/storeFromRawFile` 死代码（4.4/I6）。②诊断包与日志：`diag.zipStore` 检查写入与 close 失败并清理半成品；`Diag.export`/`copyCrashLog` 独立临时文件+rename，`cleanup` 清 `.zip.*.tmp`；诊断设置脱敏补 `pinlock_hash/pinlock_salt`；`settings_log` 扩展敏感键打码（3.2/I11）。③原子写与进程回收：`comic_cache.markDone` 原子写；`json_cache.write_hdr` 返回真实结果；`pack.packComicRange` 直接 rename 失败保留旧包清 tmp；`fetch_image_batch` 超时/停止 `isSubProcessDone(pid,true)` 阻塞回收；`local_books` 本地封面与 `wallpaper_sync` 壁纸改唯一临时文件+写校验+直接 rename（3.2/5.2/I6）。新增 TC-377，更新 baseline（prod_lines=43160/ceiling=43183，四缓存合计 1543≤1580），lint、Lua 语法与定向 21 项（377/376/375/374/370/366/362/360/299/347/293/235/220/183/74/48/78/09/10/41/58）PASS；构建 REPRODUCIBLE，NAS/飞书归档回拉一致，文档同步。
- 2026-12-31：完成第六轮静态流程审查并按建议修复（v0.8.158）：①漫画预取/批量下载：`comic_open_prefetch.cancel` 最终阻塞回收、轮询加 180s 总超时并清 `.part/.part.txt`、覆盖旧包不再先删旧包；`pack.fetchImageBatch` 子进程图片/错误改固定临时文件+写/close 校验+rename 并清理 `.tmp`，避免超时半成品被当成功图片；fallback `.comic` 标记原子写（3.2/4.4/I6）。②子进程与原子写：`local_util` 最终回收改阻塞 waitpid；`bg_cache` 进度、`update_wallpaper` 同步结果/进度（结果路径改 `Subproc.tmpPath`）、`icon_registry` 图标缓存、`settings_log` 运行版本、`chapter_cache .used`、`cover_cache` 原始错误、`subproc.client_task` 进度均改固定临时文件+校验+rename，失败/结束/scope 关闭清 `.tmp`；`updater_package.copyFile` 写/close 失败清半成品（3.2/5.2/I6）。③清理顺序与生命周期：`cache_ops` 整本缓存与 `download` 整书导出先读取子进程错误/结果再关闭 task scope，修复 cleanup 提前删 `err_file/res_file` 导致失败原因丢失或误报无结果；`cover_pipeline` 绑定在途状态清理并覆盖 res/rawerr `.tmp`；`comic_open` 隔离 `.part` 以真实 rename 结果判断；`subproc.client_task.cancel` 改阻塞回收（5.2/3.1/I6）。新增 TC-378，更新 baseline（prod_lines=43265/ceiling=43288，四缓存合计 1549≤1580），lint、Lua 语法与定向 33 项（378/377/376/375/374/373/371/370/366/365/362/360/349/346/299/294/282/220/207/183/170/105/102/101/93/78/71/58/48/42/09/10/41）PASS；构建 REPRODUCIBLE，NAS/飞书归档回拉一致，文档同步。
- 2026-12-31：完成第七轮静态流程审查并按建议修复（待发布 v0.8.159）：①原子写 close 校验：json_cache.atomic_write、chapter_cache.put、local_util.writeAtomicFile、subproc.write、cover_cache.storeFromData（源图与 bb8）、wallpaper_sync 图片落盘全部改为 write+close 双校验，close 失败删除临时文件且不 rename 覆盖旧文件；bg_cache 两处章节 HTML 追加写校验 write+close，失败计入失败并告警（3.2/5.2/I6）。②更新包安装安全：updater_package.applyPackage 写入 .part 后校验 write+close，并在 rename 到 archive_path 之前校验 package_size 与 MD5，失败清理 .part 保留旧包；packages.txt、暂存文件、恢复 journal 均校验 close 成功后再 rename（6.1/I6）。③漫画预取回收收口：新增 stopPartWorker，生命周期关闭（lifecycle_close）阻塞回收后再清 .part/.part.txt，普通取消/trim 异步回收改用 app scope 并在子进程退出后再清理，修复取消/关书时过早删文件或遗留 .part.txt 与孤儿进程（5.1/5.2）。新增 TC-379，更新 TC-349/375 静态断言；lint_xread.py、全仓 Lua 语法检查 PASS；定向 15 项（379/378/377/376/375/374/371/367/366/365/362/349/294/58/09）PASS；10_package_consistency 因尚未出包仍对齐旧部署 v0.8.158 暂 EXPECTED FAIL，待发版后复跑；生产行数 43265 未增。
- 2026-12-31：第七轮审查修复与漫画工具栏/更多面板刷新问题合并发布 v0.8.159：① 选中态样式：`panels/menu_builder.lua` 的 `ParamRow` 选中态由浅灰底黑字改黑底白字（初始态、按压态与释放后一致），覆盖正文设置「目录管理」与首页设置「翻页管理」。② 刷新收口：`uikit/repaint.lua` 新增墨水屏非闪 `soft_panel_mode()`=`[ui]`，`resume_render` 支持区域参数；`uikit/reader_toolbar.lua` 取消白天 `fast`(DU) 首帧与 `reader_toolbar_ui.lua` 0.45s 二次 ui 精修，日夜均单次非闪区域上屏；「更多」走冻结直达切换并一次刷新旧工具栏∪新面板区域；`panels/more_panel.lua` 半屏更多面板改非闪 `[ui]` 波形，解决漫画灰阶底图呼出菜单/更多面板先黑后白与夜晚多帧闪烁。③ 同步第七轮 close 双校验、更新包先校验后替换、漫画预取 stopPartWorker。新增 TC-380，更新 TC-227/237/305/359；lint、Lua 语法、定向 10 项（09/10/41/78/380/379/378/305/237/359）PASS；baseline prod_lines=43288/ceiling=43311；构建 REPRODUCIBLE，NAS/飞书归档回拉一致，本地部署已更新并复跑打包一致性 PASS。
- 2026-12-31：完成第八轮静态流程审查并按建议修复（未发布）：①更新安装兜底：`menus/update.lua` 兜底同步分支改由 `Err.safe` 包裹安装逻辑，异常时在下一拍调用 `finish_fail`，修复失败后 `_update_installing` 永久为 true 导致后续更新被拦截、同时避免 `runQuiet` 二次 `Trapper:clear` 清掉失败提示（I12/I10）。②简介补全：`book/book_intro.lua` 的 `M.ensure` 在 `Subproc.start` fork 失败时回滚 `TRIED[key]`，允许后续重新尝试补全简介（I12/I3）。③开机界面管理：`menus/boot_manage.lua` 增加 `dialogAlive()` 检查 `_miu_closed` 与 `UIManager:isWidgetShown`，弹窗关闭后 `refreshBootManage`/`syncPinRows` 不再对旧弹窗标脏刷新（B/I4）。已确认 `ffi/archiver.lua` 的 `Writer:close()` 固定返回 nil，`book_export.lua` 无法以返回值判定关闭失败，本轮不改。新增 TC-381。
- 2026-12-31：第八轮审查修复发布 v0.8.160：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；修正 TC-379 对 `updater_package` 与 `bg_cache` 的静态断言；新增 TC-381；`tests/baseline.json` 当前生产 Lua 166 文件 / 43300 行（baseline 43300、ceiling 43323）；lint、Lua 语法与定向用例（09/10/41/78/381/379/141/197/185/375/380/359）PASS；`release/0.8.160/v1/` stamp `20261231-2159` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.160。
- 2026-12-31：完成第九轮静态流程审查并按建议修复（待发布 v0.8.161）：①异步 HTTP 生命周期清理：`net/async_http.lua` 通过 `LC.add_cleanup` 注册请求清理并用 `LC.remove_cleanup` 摘除，修复直接写 `_cleanups` 且缺 `scope` 字段导致死项滞留（5.1/I6）。②壁纸同步/更新安装状态回收：`menus/update_wallpaper.lua` 的 task scope cleanup 在外部关闭/休眠时复位 `_wallpaper_syncing`、关闭 `ProgressToast`、`Trapper:clear()` 并清临时文件，`task_scope` 获取失败直接失败提示；`menus/update.lua` 的 `applyUpdateFlow` 注册 app scope cleanup，scope 关闭时复位 `_update_installing` 且成功/失败路径摘除（5.1/5.2）。③原始封面缓存：`uikit/ui_primitives.lua` 的 `cover_raw_save` 改 `.tmp` 写 `.bb8` + write/close 校验 + rename（3.2/I6）。④`uikit/util.lua` 的 `atomic_write`/`recover_previous_file`/`copy_file_stream` 补 close 校验；`move_file_safe` 安装后校验失败先恢复源文件再恢复旧目标备份，避免数据丢失（3.2/I6）。⑤漫画预取统计：`feature/cache/comic_open_prefetch.lua` 的 `.part.txt` 改 `.tmp` 原子写，超时/取消/读取后清理 `.txt.tmp`（3.2/5.2）。已确认 `uikit/util.lua` 增加后 600 行（上限 600）、`comic_open_prefetch.lua` 335 行（上限 350）。新增 TC-382，更新 `tests/baseline.json`（生产 Lua 166 文件 / 43366 行，baseline 43366、ceiling 43389）。
- 2026-12-31：第九轮审查修复发布 v0.8.161：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-382，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43366 行（baseline 43366、ceiling 43389）；lint、Lua 语法与定向用例（09/10/41/78/382/381/379/378/377/375/370/359/185/197/141）PASS；`release/0.8.161/v1/` stamp `20261231-2329` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.161；已推送 GitHub。
- 2026-12-31：完成第十轮静态流程审查并按建议修复（待发布 v0.8.162）：①检查更新状态回收：`menus/update.lua` 的 `checkForUpdateInteractive` 注册 app scope cleanup，外部关闭/休眠时作废旧 attempt、复位 `_update_checking`、取消 40s 检查锁并关闭检查弹窗，`withBackend` 回调与 `on_result` 增加 attempt/cancelled 守卫，正常 `done()` 摘除 cleanup（5.1/5.2/I12）。②关于本机面板回收：`menus/update_about.lua` 增加 `_about_cleanup_entry`，app scope 关闭时置空 entry、`UpdateJobs.cancelAboutFetch` 取消拉取并复位 loading/fetch，清理 `_about_panel/_about_server_row` 与 `_more_panel_view` 并关闭仍显示的 About 面板；`menus/update_jobs.lua` 的 `cancelAboutFetch` 摘除 cleanup 并复位 `_about_panel_loading`（5.1/5.2/I12）。③缓存清理进度回收：`menus/cache.lua` 的 `runClear` 捕获 `scope/LC`，注册 app scope cleanup，scope 关闭时取消 `task` 并关闭 sticky `ProgressToast`、标记 finished，`finish` 首次执行摘除 cleanup，clientTask/Poll 改用捕获的 scope（5.2/I6）。审查其余 `session/open_book.lua`、`net/backend.lua`、`quick/reading_ops.lua`、`feature/home_sync.lua`、`data/book_filter.lua`、`menus/cache.lua` 的 `refreshUsageAsync` 等未发现本轮必须修复项。新增 TC-383，更新 `tests/baseline.json`（生产 Lua 166 文件 / 43419 行，baseline 43419、ceiling 43442；`update_about` 299≤300、`update` 548≤600、`cache` 610、`update_jobs` 180）。
- 2026-12-31：第十轮审查修复发布 v0.8.162：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-383，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43419 行（baseline 43419、ceiling 43442）；lint、Lua 语法与定向用例（`383/09/78/185/197/382/381/379/378/375/359/141/41/10`）PASS（报告 `20270101-000123`、`20270101-000247`、`20270101-000437`、`20270101-000614`）；`release/0.8.162/v1/` stamp `20270101-0004` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.162；已推送 GitHub。
- 2026-12-31：完成第十一轮静态流程审查并按建议修复（待发布 v0.8.163）：①目录加载状态回收：`host/shelf_ui.lua` 的 `showBookCatalog` 为 app scope 注册 cleanup，scope 关闭/休眠时关闭 sticky 进度提示、置 cancelled 并作废旧回调与目录空重试，正常回调/重试前摘除 cleanup（5.1/5.2/I12）。②书架无缓存打开锁回收：`book/bookshelf_view.lua` 的 `openShelf` 捕获 app scope 并注册 cleanup，scope 关闭或登录/取书架回调因作用域关闭丢失时复位 `_shelf_net_pending` 并恢复首页心跳；`fetchShelfTask` 支持传入捕获 scope，避免任务回挂新 app scope（5.1/5.2/I12）。③移除书籍失败恢复：`feature/cache/remove.lua` 的 `_doRemoveBook` 在乐观删除本地书架后注册 app scope cleanup，scope 关闭或异步登录/删除失败时 `restore_once` 恢复本地书架缓存并摘除 cleanup，成功/换号后摘除 cleanup 不误恢复（5.1/5.2/I12）。同时补充审查 `menus/test.lua`、`feature/feature_home.lua`、`quick/reading_ops.lua`、`feature/cache/download.lua`、`menus/cache.lua`、`menus/autosleep.lua` 等异步入口，未发现本轮必须修复项。新增 TC-384，更新 TC-332 检查更新声明契约，更新 `tests/baseline.json`（生产 Lua 166 文件 / 43489 行，baseline 43489、ceiling 43512）。
- 2026-12-31：第十一轮审查修复发布 v0.8.163：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-384，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43489 行（baseline 43489、ceiling 43512）；lint、Lua 语法与定向用例（`384/09/78/332/338/89/337/327/202/162/184/375/41/10`）PASS（报告 `20270101-001621`、`20270101-001809`、`20270101-002036`）；`release/0.8.163/v1/` stamp `20270101-0018` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.163；已推送 GitHub。
- 2027-01-01：完成第十二轮静态流程审查并按建议修复（待发布 v0.8.164）：①首页骨架等待标记回收：`home/home_screen.lua` 新增 `clear_skeleton_pending` 并在首页 scope 注册 cleanup，scope 提前关闭时复位 `_home_skeleton_pending` 并关闭骨架，定时器触发时先摘除 cleanup（5.1/5.2/I12）。②简介补全重试恢复：`book/book_intro.lua` 的 `ensure` 增加 `settled` 与 scope cleanup，scope 关闭或子进程失败时释放 `TRIED[key]` 允许重试，成功/空结果保持 settled，新增 `on_fail` 回调，未传 scope 回退 `LC.app()`（5.2/I6）。③维护管理测试连接回调失效：`menus/test.lua` 弹窗 scope 注册 cleanup，关闭时递增 `test_gen` 并复位 `test_running`，丢弃迟到的 `backend.testConnection` 结果，避免写入已关闭控件（5.1/5.2/I12）。新增 TC-385，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43535 行，baseline 43535、ceiling 43558）。
- 2027-01-01：第十二轮审查修复发布 v0.8.164：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-385，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43535 行（baseline 43535、ceiling 43558）；lint、Lua 语法与定向用例（`385/09/78/296/332/162/202/338/375/376/381/383/384`、发布后 `41/10/09/78/385`）PASS（报告 `20270101-004010`、`20270101-004112`、`20270101-004210`）；`release/0.8.164/v1/` stamp `20270101-0041` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.164；已推送 GitHub。
- 2027-01-01：完成第十三轮静态流程审查并按建议修复（待发布 v0.8.165）：①首页最近阅读刷新跨 scope 收口：`feature/feature_home.lua` 的 `api.refreshRecentBook` 捕获首页 scope，`left_scope` 直接返回，失败 toast 绑定捕获 scope 且校验 `MiuiHome.is_shown()`/`live_home(self)`（5.1/5.2/I12）。②首页更新失败弹窗收口：`buildHomeActions` 失败 `next_tick` 改用捕获 `lscope` 并在弹窗前校验 `live_home(self)`（5.1/5.2/I12）。③首页冷启动书架失败收口：`home/home_screen.lua` 的 `done_cold` 忽略 `left_scope`（5.2/I12）。新增 TC-386，更新 TC-363 多行调用断言；更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43543 行，baseline 43543、ceiling 43566，`feature_home_lines_max=550`）。
- 2027-01-01：第十三轮审查修复发布 v0.8.165：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-386，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43543 行（baseline 43543、ceiling 43566）；lint、Lua 语法与定向用例（`386/09/385/384/383/357/363/332/162/296/338/375/376/381`、发布后 `41/10/09/78/386`）PASS；按约定未主动执行全量回归；`release/0.8.165/v1/` stamp `20270101-0107` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.165；已推送 GitHub。
- 2027-01-01：完成第十四轮静态流程审查并按建议修复（待发布 v0.8.166）：① 本地书架打开目标文档校验：`quick/local_books.lua` 的 `_whenReaderPainted` 轮询重试改为继续携带 `expected`，修复第二拍起 `expected` 丢失后旧文档被误判 ready、提前触发 `after_open` 关闭书架露出首页（5.1/5.2/I12）。② 本地书连点代次收口：`openLocalBook` 增加 `_local_open_gen` 打开代次，旧 `doOpen` 直接退出，`after_open` 经 `deliver_after_open` 仅当前代次可执行（5.1/5.2/I12）。新增 TC-387，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43551 行，baseline 43551、ceiling 43574）。
- 2027-01-01：第十四轮审查修复发布 v0.8.166：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-387，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43551 行（baseline 43551、ceiling 43574）；lint、Lua 语法与定向用例（`387/09/153/228/233/259/266/267/269/277/278/314/332/333/349/377/51/60`、发布后 `41/10/09/78/387`）PASS；按约定未主动执行全量回归；`release/0.8.166/v1/` stamp `20270101-0716` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.166；已推送 GitHub。
- 2027-01-01：完成全量回归 12 条失败项修复（待发布 v0.8.167）：归档旧 `full.tsv` 后从零执行 384 例得到 372 PASS / 12 FAIL，逐条核对确认均为历史静态契约/棘轮与当前重构实现不一致（无新增生产缺陷）：① `TC-144/183/286/289/294` 同步检查更新显式 `app_scope` 传参及完整函数体切片；② `TC-208` 同步 ParamRow 选中态三目前景色并保留无灰色检查；③ `TC-274` 同步 `resume_render` 第三参 `region`；④ `tests/baseline.json` `reader_toolbar_lines_max` 420→424（当前 424，按约定不拆分热点文件，生产 166 文件 / 43551 行不变）；⑤ `view_lifecycle_whitelist.json` 登记 boot_manage 1 / update_about 2 / quick/close 4 处窗口身份判断，total 85→88；⑥ `TC-372/373` 经 `xread_src` 注入路径，清除 7 处测试路径字面量；⑦ 提交上轮遗留 `TC-341` 工具栏夜间刷新契约（6.2/6.3）。
- 2027-01-01：全量回归失败项修复发布 v0.8.167：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；`tests/baseline.json` 当前生产 Lua 166 文件 / 43551 行（baseline 43551、ceiling 43574）；lint、定向 18 项（`144/183/208/274/286/289/291/293/294/297/302/310/372/373/341/09/58/290`）与发布后 `09/10/41/78/290` PASS；按约定未再重复执行全量回归；`release/0.8.167/v1/` stamp `20270101-1026` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.167；已推送 GitHub。
- 2027-01-01：完成第十五轮静态流程审查并按建议修复（待发布 v0.8.168）：① 切换书源确认回调 scope：`quick/reading_ops.lua` 的 `MessageBox.confirm` 确认回调 `WallClock.next_tick(...)` 漏传 scope，`LC.next_tick` 直接丢弃导致点「切换」无动作，现补 `WallClock.app_scope()`（5.1/5.2/I12）。② 书架管理弹窗关闭后回调收口：`menus/server.lua` 原回调仅校验 `home_alive()`，点卡片外/返回关闭弹窗后在途登录、删除完成、移动分组与错误/toast 仍会重开弹窗、弹分组菜单或写回旧弹窗；现新增 `dialog_closed`/`markClosed`/`closeDialog`/`dialog_alive`，关闭/点外/返回统一失效，在途回调必须先过 `dialog_alive()`，删除完成仅在弹窗存活时重建，移动成功仍更新缓存/刷新标记但关闭后不弹 toast（5.1/5.2/I12）。新增 TC-388，同步 TC-357/TC-375 旧断言；更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43564 行，baseline 43564、ceiling 43587）。
- 2027-01-01：第十五轮审查修复发布 v0.8.168：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-388，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43564 行（baseline 43564、ceiling 43587）；lint、定向（`388/375/357/78/294/290/296`）与发布后（`09/10/41/78/290/294/388/357/375/296`）PASS（报告 `20270101-104344`、`20270101-104435`）；按约定不进行全量回归测试；`release/0.8.168/v1/` stamp `20270101-1044` `REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.168；已推送 GitHub。
- 2027-01-01：完成第十六轮静态流程审查并按建议修复（待发布 v0.8.169）：缓存选书/删书入口视图 scope 收口：`feature/cache/cache_ops.lua` 的 `removeBookFlow`（无指定书时选书移除）与 `chooseBookToCache` 原来仅在 `withBackend`/`ensureLoginAsync` 回调校验 auth epoch，未绑定当前首页/正文视图 scope；用户触发后离开首页或退出正文，探活/登录/后台拉取书架完成后仍会在新页面 `UIManager:show(Menu)` 弹出旧书架选择菜单或错误提示。现新增 `currentViewScope`/`scopeAlive`，两处入口点击时捕获当前 home/book scope，`withBackend`、`ensureLoginAsync`（显式 `{scope=scope}`）与 `fetchShelfAsync`（新增 scope/alive 参数并透传 `clientTask`）全程校验存活，fallback 失败回调也校验 alive，离页后旧回调直接丢弃且后台任务随 scope 取消。新增 TC-389，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43582 行，baseline 43582、ceiling 43605）。
- 2027-01-01：第十六轮审查修复发布 v0.8.169：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-389，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43582 行（baseline 43582、ceiling 43605）；lint、定向（`389/270/09/78/388/385/386/387`）与发布后（`09/10/41/78/389/270/388`）PASS（报告 `20270101-115503`、`20270101-115557`）；按约定不进行全量回归测试；`release/0.8.169/v1/` stamp `20270101-1155` `REPRODUCIBLE`，tar 579996 B md5 `0a68b35f1f18747daf41f6cfdc7235ba`、`.tar.gz.md5` 33 B md5 `7e3ef6cfa1a38cb07b773391fb21e101`、zip 706963 B md5 `18618a9f2601adbf1c80c80602a37b35`、`.zip.md5` 33 B md5 `d0b92737de86717abd1b815df6f193c7`、`filelist.json` 294 B md5 `3fbace30d4677555693f4243acbf6259`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.169；已推送 GitHub。
- 2027-01-01：完成第十七轮静态流程审查并按建议修复（待发布 v0.8.170）：移除书籍确认后登录等待 scope 收口：`feature/cache/remove.lua` 的 `_doRemoveBook` 在乐观移除本地书架后调用 `ensureLoginAsync` 未显式传 scope，默认绑定当前 home/book scope；用户确认删除后立即离开首页或打开别的书，登录等待方随视图 scope 关闭被静默取消，服务器删除不执行且本地书架缓存不回滚（只能等退出应用时 app cleanup 恢复）。现显式传 `{ scope = app_scope, on_cancel = function() restore_once() end }`，登录等待绑定 app scope，离页后仍继续完成删除或回滚本地书架；同时捕获来源视图 scope，登录失败、后台任务失败与移除失败提示仅在来源视图存活时展示，离开后不再在阅读页弹旧提示（5.1/5.2/I12）。新增 TC-390，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43587 行，baseline 43587、ceiling 43610）。
- 2027-01-01：第十七轮审查修复发布 v0.8.170：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-390，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43587 行（baseline 43587、ceiling 43610）；lint、定向（`390/384/389/270/09/78`）与发布后（`09/10/41/78/390/270/384`）PASS（报告 `20270101-121208`、`20270101-121303`）；按约定不进行全量回归测试；`release/0.8.170/v1/` stamp `20270101-1212` `REPRODUCIBLE`，tar 580083 B md5 `ea651664328409925651568949887680`、`.tar.gz.md5` 33 B md5 `0517bcb9094625d6c78ea4994c447466`、zip 707065 B md5 `b35c0f30c39eb55b0ba9422879542ebb`、`.zip.md5` 33 B md5 `4f47feed24f12e53d085b6a0e290b665`、`filelist.json` 294 B md5 `558b0e461f8cbd53ccea879734812a13`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.170；已推送 GitHub。
- 2027-01-01：完成第十八轮静态流程审查并按建议修复（待发布 v0.8.171）：书架无缓存网络打开视图 scope 收口：`book/bookshelf_view.lua` 的 `showBookshelf` 在无缓存走网络取书架时 `fetchShelfTask` 未显式传 scope，默认回退 app scope；用户离开首页或正文（例如从目录返回触发无缓存刷新后再退出页面）后，后台取书架完成仍会调用 `renderBooks` 把旧书架渲染到当前页面，失败时还会弹旧「获取书架失败」提示。现于网络分支捕获当前 home/book 视图 scope，`fetchShelfTask` 显式传入该 scope（缺失才回退 app scope），回调首先校验 `view_alive()`，离页后任务随视图 scope 取消且迟到回调直接丢弃（5.1/5.2/I12）。新增 TC-391，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43594 行，baseline 43594、ceiling 43617）。
- 2027-01-01：第十八轮审查修复发布 v0.8.171：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-391，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43594 行（baseline 43594、ceiling 43617）；lint、定向（`391/390/384/270/09/78`）与发布后（`09/10/41/78/391/390/270`）PASS（报告 `20270101-121957`、`20270101-122036`）；按约定不进行全量回归测试；`release/0.8.171/v1/` stamp `20270101-1220` `REPRODUCIBLE`，tar 580167 B md5 `738277205f6570df7c38833b1ce66126`、`.tar.gz.md5` 33 B md5 `895f3e158b39fbfbb88ad49dd99854bc`、zip 707140 B md5 `3a4718419df5fbef092d0ed68d85db4f`、`.zip.md5` 33 B md5 `c5d8034e55daf025bcba5a0a63fc4890`、`filelist.json` 294 B md5 `b409c12ece20c32ecbc2fd9a402ca301`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.171；已推送 GitHub。
- 2027-01-01：完成第十九轮静态流程审查并按建议修复（待发布 v0.8.172）：书架无缓存网络打开入口视图 scope 收口：`book/bookshelf_view.lua` 的 `openShelf` 在无缓存走网络打开书架时，cleanup、`ensureLoginAsync` 与 `fetchShelfTask` 均绑定 app scope；用户从首页快捷面板点「我的书架」后、探活/登录/取书架未完成时离开首页，回调仍把书架盖到当前页面，失败时也会在其他页面弹旧提示。现 openShelf 捕获当前 home/book 视图 scope 作为 `task_scope`（无视图 scope 的启动直达书架场景回退 app scope），cleanup、登录等待与取书架任务统一使用该 scope；离页立即复位 `_shelf_net_pending`、恢复首页心跳并取消任务，迟到回调丢弃（5.1/5.2/I12）。新增 TC-392，同步 TC-384 旧断言，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43597 行，baseline 43597、ceiling 43620）。
- 2027-01-01：第十九轮审查修复发布 v0.8.172：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-392，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43597 行（baseline 43597、ceiling 43620）；lint、定向（`392/391/390/384/270/09/78`）与发布后（`09/10/41/78/392/391/390/270`）PASS（报告 `20270101-123121`、`20270101-123205`）；按约定不进行全量回归测试；`release/0.8.172/v1/` stamp `20270101-1231` `REPRODUCIBLE`，tar 580183 B md5 `9df20fe73288140537eaf2b8e8b57221`、`.tar.gz.md5` 33 B md5 `3eab886b8e1b718b21add80bd57d6ea6`、zip 707155 B md5 `c1a00f448f9f6149dd8b47b084c717a6`、`.zip.md5` 33 B md5 `4de4194630d53d67e33947a1fc8b01c0`、`filelist.json` 294 B md5 `1d4356c1d8bee6824fe945d9a16413ca`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.172；已推送 GitHub。
- 2027-01-01：完成第二十轮静态流程审查并按建议修复（待发布 v0.8.173）：①缓存清理取消失效：`menus/cache.lua` 的 `runClear` 把 `backend.clientTask(...)` 成功返回的单个 task 表错误解构为 `local ok_task, t = ...; task = t`，成功时第二返回值为 nil，`task` 恒为 nil，取消清理或 app scope 关闭时无法 `task.cancel()`，后台清理子进程继续删除缓存；现改为直接接收 task，缺失时 `finish(false, 0, "后台任务不可用")` 并返回（5.1/5.2/I12）。②封面重试拉书架去重失效：`cache/cover_pipeline.lua` 的封面重试同样错解构后判断 `if ok_task and task then return end`，条件恒 false，立即清掉 `_cover_retry_fetching`，可能在途取书架未结束又发起重复任务；现改为 `local task = clientTask(...); if task then return end`（5.1/5.2/I12）。③首页打开迟到回调弹回：`feature/feature_home.lua` 的 `api.openHome` 无缓存路径 `withBackend -> ensureLoginAsync` 回调缺少代次与离页守卫，慢探活或登录期间用户离开首页、打开书或本地书架后，迟到回调仍执行 `showHome` 弹回首页；现新增 `open_token` 与 `still_current()`（校验 token、当前上下文无 document、无 `_opening_book`/`open_path`、无存活 `_shelf_view`/`_local_view`），`withBackend` 回调与 `open_after_login` 均校验后才调用 `showHome`（5.1/5.2/I12）。新增 TC-393，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43613 行，baseline 43613、ceiling 43636，`feature_home_lines_max=570`）。
- 2027-01-01：第二十轮审查修复发布 v0.8.173：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-393，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43613 行（baseline 43613、ceiling 43636）；lint、定向（`393/383/292/277/268/93/101/78`）与发布后（`09/10/41/78/393/383/292/277`）PASS（报告 `20270101-125802`、`20270101-125929`）；按约定不进行全量回归测试；`release/0.8.173/v1/` stamp `20270101-1259` `REPRODUCIBLE`，tar 580218 B md5 `f7a5fa1ffd57c8108a107102cf6b7a73`、`.tar.gz.md5` 33 B md5 `70ee7c46693ed5098967ae519cca25e3`、zip 707224 B md5 `ff05b65833bbc7690869d96c8443e965`、`.zip.md5` 33 B md5 `74a7776802be35d46e1633bc09e4add7`、`filelist.json` 294 B md5 `2cc7a68e69976cf73c24639f5d777310`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.173；已推送 GitHub。
- 2027-01-01：完成第二十一轮静态流程审查并按建议修复（待发布 v0.8.174）：①子进程降级回调缺失：`net/backend.lua` 的 `api.clientTask` 在子进程模块存在但 `Subproc.available()` 为 false 时只返回 `nil, "unavailable"` 而不调度 `on_done`，而各调用方按约定在 `task_err == "unavailable"` 时跳过立即失败、等待统一回调，导致搜索加书架进度卡、书架管理、整本缓存等入口在降级环境无响应/挂起；现对 `unavailable` 下一拍回调 `on_done(false, nil, "当前环境不支持后台任务")`，与模块缺失分支保持一致（5.1/5.2/I12）。②书架管理分组任务失败重复弹错：`menus/server.lua` 的 `shelf.manage.groups` 未捕获 `task_err`，直接 `if not task then on_done(...)`，与 `clientTask` 降级下一拍回调叠加重复提示，且 fork 失败丢失真实错误；现捕获 `task_err`，仅 `task_err ~= "unavailable"` 时回调并透传 `task_err or "无法启动后台任务"`（5.1/5.2/I12）。③缓存面板关闭后仍启动统计任务：`menus/cache.lua` 的 `refreshUsageAsync` 未校验 `panel_closed`，关闭面板后已排队的刷新定时器仍会启动 `cache.stats` 后端子进程；现函数入口 `if panel_closed then return nil end`（3.2/5.1/I12）。新增 TC-394，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43618 行，baseline 43618、ceiling 43641）。
- 2027-01-01：第二十一轮审查修复发布 v0.8.174：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-394，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43618 行（baseline 43618、ceiling 43641）；lint、定向（`394/393/345/355/72/09/78`）与发布后（`09/10/41/78/394/393/345/355/72`）PASS（报告 `20270101-132537`、`20270101-132641`）；按约定不进行全量回归测试；`release/0.8.174/v1/` stamp `20270101-1326` `REPRODUCIBLE`，tar 580301 B md5 `04c6ac9af27eebb381ded15b1cf6b240`、`.tar.gz.md5` 33 B md5 `31f31f0222abb642aa93f085cb202f83`、zip 707259 B md5 `9325fc48544baf6f6b84db7c664508e1`、`.zip.md5` 33 B md5 `10808639f55a9779ac38fe46c062877c`、`filelist.json` 294 B md5 `d1ae0e3aebea5b8b0a071905c91a8e39`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.174；已推送 GitHub。
- 2027-01-01：完成删除书籍文案与白天删书书架闪烁修复（v0.8.175）：①删除书籍确认弹窗正文“移除”改“删除”、按钮“移除”改“删除”，同步排查其他删书提示与本地阅读/本地书架弹窗：`feature/cache/remove.lua` 正文改 `删除「%1」？`、`ok_text = "删除"`、失败提示统一“删除失败”；`feature/cache/cache_ops.lua` 菜单标题改“选择要删除的书”；`menus/server.lua` 批量删除说明改“都会删除”；`quick/local_books.lua` 的 `confirmDeleteLocalBook` 正文改“删除本机的「%1」？”、按钮改“删除”；全仓生产 Lua 残留“移除”均为非用户可见文案（3.1/I3）。②白天模式删除书籍成功后当前书架整页闪烁：`remove.lua` 的 `_refreshShelvesAfterRemove` 原先调用 `showBookshelf`→`showMiuiShelfGrid` 关闭并重建书架，白天 e-ink 下 `[partial]` 整屏清底刷新；现 `uikit/full_shelf_view.lua` 新增 `GridShelfWidget:updateBooks(books, page)` 原地重算当前页并用普通 `"ui"` 刷新，`host/shelf_ui.lua` 新增 `refreshMiuiShelfGrid` 复用存活视图同步 books/page/封面，`cache/remove.lua` 改走原地刷新，`quick/local_books.lua` 本地书架删除后原地 `updateBooks(miui_books)`（3.2/6.1/I12）。新增 TC-395，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43640 行，baseline 43640、ceiling 43663）。
- 2027-01-01：删除书籍文案与白天书架闪烁修复发布 v0.8.175：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-395，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43640 行（baseline 43640、ceiling 43663）；lint、定向（`09/60/61/73/78/89/202/294/296/390/395`）与发布后（`09/10/41/78/294/390/395`）PASS（报告 `20270101-140149`、`20270101-140753`）；按约定不进行全量回归测试；`release/0.8.175/v1/` stamp `20270101-1404` `REPRODUCIBLE`，tar 580751 B md5 `0c4de569a7c0009d2e4e68c68cd89fe1`、`.tar.gz.md5` 33 B md5 `2b2e9a0cd1b47f6a2abb3aaa24723ae9`、zip 707600 B md5 `129707ec6cf20ad7002dfed8acfb8c62`、`.zip.md5` 33 B md5 `d0260076a41ffd87262d0938b9f41d56`、`filelist.json` 294 B md5 `64a7606f77153f8f051a8738fe07ea5e`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.175；本轮未要求推送 GitHub。
- 2027-01-01：完成第二十二轮静态流程审查并按建议修复（待发布 v0.8.176）：统一 `backend.clientTask` 返回 `unavailable` 时的降级回调契约，修复 8 处调用方立即失败/重复执行：① `host/shelf_ui.lua` 的 `showBookCatalog` 声明 `unavailable` 标记，不再立即关 toast 弹“目录为空”且下一拍回调跳过 `attempt < 1` 重试，避免重复弹错与无效重试（3.2/5.1/I12）；② `feature/cache/remove.lua` 的 `_doRemoveBook` 捕获 `task_err`，仅非 `unavailable` 启动失败立即恢复并提示“删除失败”，`unavailable` 交由 `on_done` 统一回滚提示（3.2/I12）；③ `quick/reading_ops.lua` 的 `switchBookSource` 仅非 `unavailable` 启动失败才立即收掉进度并提示“获取书源失败”，`unavailable` 交给回调（3.2/I12）；④ `feature/feature_home.lua` 的 `searchAndAddBook` 搜索任务仅非 `unavailable` 立即提示 `搜索失败：%1`，`unavailable` 交给回调（3.2/I12）；⑤ `menus/cache.lua` 的 `runClear` 捕获 `task_err`，`unavailable` 不立即 `finish`，交给回调统一失败提示与占用刷新（3.2/I12）；⑥ `net/backend.lua` 的 `ensure_login_async` 捕获 `task_err`，仅非 `unavailable` 立即失败，`unavailable` 保留登录取消句柄等下一拍 `on_done` 统一原因（3.2/5.1/I12）；⑦ `net/backend.lua` 的 `testConnection` 在 `unavailable` 时交由 `finish_health` 统一记录后端不可用与实际原因（3.2/I12）；⑧ `cache/cover_pipeline.lua` 封面补拉在 `unavailable` 时直接返回，避免立即 `processBooks` 后下一拍 `fetchedShelf` 再处理一次（3.2/I12）。新增 TC-396，同步 TC-390/393 静态断言，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43655 行，baseline 43655、ceiling 43678）。
- 2027-01-01：第二十二轮审查修复发布 v0.8.176：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-396，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43655 行（baseline 43655、ceiling 43678）；lint、定向（`09/72/78/294/296/345/349/350/354/355/363/375/390/393/394/395/396`）与发布后（`09/10/78/294/296/390/393/394/395/396`）PASS（报告 `20270101-142433`、`20270101-142556`）；按约定不进行全量回归测试；`release/0.8.176/v1/` stamp `20270101-1425` `REPRODUCIBLE`，tar 580924 B md5 `bd5af28ea0b0bfb496a576adf0439200`、`.tar.gz.md5` 33 B md5 `e812e88546146f59952ca0b80ba88e3b`、zip 707793 B md5 `e12f455a9c10c64b6d79a1e2ba87a3df`、`.zip.md5` 33 B md5 `507c948ed8cfd909912a202581675a77`、`filelist.json` 294 B md5 `967e85ce7573005f27b980543877a544`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.176；已推送 GitHub。
- 2027-01-01：完成第二十三轮静态流程审查并按建议修复（待发布 v0.8.177）：目录重试期间 cleanup 被提前摘除：`host/shelf_ui.lua` 的 `showBookCatalog` 在 `clientTask` 回调进入成功/重试/失败分支前无条件 `close_catalog_toast()`，首次失败等待 0.8s 重试时已关闭 sticky 进度提示并 `detach_cleanup`；用户离页/休眠后 app cleanup 不再执行，`cancelled` 未置位，迟到重试仍会重新弹加载提示或目录为空。现仅在最终成功/最终失败分支关闭 toast 与摘除 cleanup，重试期间保持进度提示与清理入口有效；同时将 `clientTask` 返回值命名由 `ok_task` 同步为 `task/task_err`（5.1/5.2/I12）。新增 TC-397，同步 TC-396，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43656 行，baseline 43656、ceiling 43679）。
- 2027-01-01：第二十三轮审查修复发布 v0.8.177：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-397，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43656 行（baseline 43656、ceiling 43679）；lint、定向（`09_syntax/78_production_slim/294/390/393/394/395/396/397`）与发布后（`09/10/41/78/294/390/393/394/395/396/397`）PASS（报告 `20270101-143943`、`20270101-144029`）；按约定不进行全量回归测试；`release/0.8.177/v1/` stamp `20270101-1439` `REPRODUCIBLE`，tar 580928 B md5 `fd6b8609e1fbb4568460c8ecd6fb1034`、`.tar.gz.md5` 33 B md5 `8ee4b13bfd51543fe74f0f8c9f6296b2`、zip 707798 B md5 `d74525cedba62cc0d893ec8a3d3c98d9`、`.zip.md5` 33 B md5 `00ff7059034533ca1d8cd48cbfa3dfdf`、`filelist.json` 294 B md5 `92499f6beadcf379c8d1c8bff937c289`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.177；已推送 GitHub。
- 2027-01-01：完成第二十四轮静态流程审查并按建议修复（待发布 v0.8.178）：阅读页脚页码估算兜底对 nil 目录取长度：`quick/comic_landing.lua` 的 `ReaderFooter.textGeneratorMap.page_progress` 在目录与快照均不可用且文档路径与 session `doc_path` 不一致（`doc_span` 为 nil）时走 `local span = doc_span or (#toc and #toc > 0 and #toc) or 1`；若 `footer.ui.toc` 未就绪或 `toc.toc` 为 nil，对 nil 执行 `#toc` 会抛错，页脚页码中断。现改为 `(type(toc) == "table" and #toc > 0 and #toc)`，缺失时回退 span=1，保留 estimate/raw 兜底（2.4/1.4/I12）。新增 TC-398，更新 `tests/CASE_INDEX.md`，复算 `tests/baseline.json` 指标（生产 Lua 166 文件 / 43656 行，baseline 43656、ceiling 43679，无变化）。
- 2027-01-01：第二十四轮审查修复发布 v0.8.178：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-398，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43656 行（baseline 43656、ceiling 43679）；lint、定向（`09_syntax/104_comic_footer_paint/11_paging_footer/12_catalog_jump_footer/294/390/393/394/395/396/397/398/78`）与发布后（`09/10/41/78/104/11/12/294/390/393/394/395/396/397/398`）PASS（报告 `20270101-153628`、`20270101-155143`）；按约定不进行全量回归测试；`release/0.8.178/v1/` stamp `20270101-1536` `REPRODUCIBLE`，tar 580920 B md5 `1625963924498185ee434c00cc949dc7`、`.tar.gz.md5` 33 B md5 `f623f02b4bc95e4232e48ab915bf5836`、zip 707795 B md5 `b1d330cff8728ec6db13a2e8f7114952`、`.zip.md5` 33 B md5 `b781727dacaf9904c68b58f16b9de426`、`filelist.json` 294 B md5 `ccbdb80b5097c9c8ca3a266297201be5`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.178；已推送 GitHub。
- 2027-01-01：完成第二十五轮静态流程审查并按建议修复（待发布 v0.8.179）：首页心跳重启后旧探活回调污染状态/覆盖新定时器：`home/home_ticker.lua` 的 `startHomeTicker` 只取消当前定时器，在途 `BackendProbe.check` 回调无代次校验；旧回调迟到仍会改写 `_health_ok`/`_local_net_down`/`fail_streak`、后端冷却与状态通道，并调用旧 `arm()` 覆盖或清除重启后的新定时器 key。现引入 `self._home_ticker_gen` 启动代次，`startHomeTicker`/`stopHomeTicker` 均推进代次，`arm`、`tick`、`on_probe` 入口先校验代次并丢弃旧回调，消除状态污染和定时器串扰（2.4/4.3/I12）。新增 TC-399（静态契约 + luajit 运行态旧回调测试），更新 `tests/CASE_INDEX.md`，更新 `tests/baseline.json`（生产 Lua 166 文件 / 43662 行，baseline 43662、ceiling 43685）。
- 2027-01-01：第二十五轮审查修复发布 v0.8.179：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-399，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43662 行（baseline 43662、ceiling 43685）；lint、定向（`399/296/332/349/276/114/142/149/268/398/58`）与发布后（`09/10/41/78/399/398/296/332/349/276/114/142/149/268/58`）PASS（报告 `20270101-161649`、`20270101-163424`，分别 11/15 项全 PASS）；按约定不进行全量回归测试；`release/0.8.179/v1/` stamp `20270101-1619` `REPRODUCIBLE`，tar 580972 B md5 `fdfcb15a4c9391fd51e991d602cfdb57`、`.tar.gz.md5` 33 B md5 `951d7455fc0515de59a56a65ac9a1492`、zip 707840 B md5 `9757510e20c69749886549a8cdce4148`、`.zip.md5` 33 B md5 `6020a72fcf9de9cd8c9c9b37ac6f8f39`、`filelist.json` 294 B md5 `05781d52f0e8d57c56a4bc4b02ddef21`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.179；已推送 GitHub。
- 2027-01-01：完成第二十六轮静态流程审查并按建议修复（待发布 v0.8.180）：更新安装中断恢复目标路径缺少分隔符：`menus/updater_package.lua` 的 `recoverInterruptedInstall` 将 journal 插件根路径去掉结尾 `/` 后用于校验，但回滚旧文件/删除新文件时直接 `journal_root .. e.rel` 拼接，目标变成插件目录同级的错误路径；中断恢复无法还原旧文件或删除新文件，却清理 journal/备份，造成半更新残留。现改为 `journal_root .. "/" .. e.rel`，与备份路径拼接一致。新增 TC-400（静态契约 + luajit 运行态中断恢复测试），更新 `tests/CASE_INDEX.md`；`tests/baseline.json` 保持生产 Lua 166 文件 / 43662 行（单行等价替换，baseline 43662、ceiling 43685）。
- 2027-01-01：第二十六轮审查修复发布 v0.8.180：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-400，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43662 行（baseline 43662、ceiling 43685）；lint、预发布定向（`400/376/367/303/29/185/281/232/180/296/399/58`）与发布后定向（`09/10/41/78/400/376/399/296/332/349/276/114/142/149/268/58`）PASS（报告 `20270101-172759`、`20270101-173054`，分别 12/16 项全 PASS）；按约定不进行全量回归测试；`release/0.8.180/v1/` stamp `20270101-1730` `REPRODUCIBLE`，tar 580971 B md5 `2aec12fd85c8f3888b1fb0a53f7cb27c`、`.tar.gz.md5` 33 B md5 `e3c41dfec73c8f499787ce0872f8caea`、zip 707839 B md5 `9b403b5fb3f012a214cb67e9d315c333`、`.zip.md5` 33 B md5 `40c410f8c1d57e95e2d98c36cd77b41d`、`filelist.json` 294 B md5 `8436bf41aeacc6c4e78f1fc12eb0a3d6`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.180；已推送 GitHub。
- 2027-01-01：完成第二十七轮静态流程审查并按建议修复（待发布 v0.8.181）：冷启动正文「系统管理」误调 `FileManager:showFiles` 退出阅读：`feature/feature_home.lua` 的 `openReaderMenuFromHome` 原先只通过 `reader_alive(ui)` 检查 `ui.menu` 名称含 `readermenu` 且 `Context.in_stack(ui)`；冷启动阶段 `runtime.ui` 尚未登记或 ReaderUI 菜单未创建时，即便 `ReaderUI.instance` 已带 `document` 且在窗口栈，判定仍为 false，触发 `FileManager:showFiles()` 关闭现有 FileManager/顶掉阅读并出现 `open_book`/`close_book switching=true read=0s`；同时候选列表未包含 `ReaderUI.instance`，无法直接打开活动阅读器菜单。现新增 `alive_ui(ui)`：窗口栈内且已有 `document` 即视为活动阅读器（保留菜单就绪判定），`reader_alive(ui)` 在传入对象失配时回退检查 `ReaderUI.instance`；并将 `ReaderUI.instance` 加入菜单候选，避免冷启动误调用 `showFiles` 退出阅读，确保活动阅读器系统菜单可直接打开（1.1/2.1/5.1/I1/I2/I12）。新增 TC-401（静态契约 + luajit 运行态：冷启动 `runtime.ui=nil`、FM menu 未就绪时不得调用 `showFiles` 且打开 ReaderUI 菜单；陈旧 off-stack ReaderUI 才补建 FM 宿主），更新 `tests/CASE_INDEX.md`，更新 `tests/baseline.json`（生产 Lua 166 文件 / 43672 行，baseline 43672、ceiling 43695，`feature_home_lines_max` 570→580）。
- 2027-01-01：第二十七轮审查修复发布 v0.8.181：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-401，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43672 行（baseline 43672、ceiling 43695，`feature_home_lines_max=580`）；lint、预发布定向（`401/315/294/295/296/78/09/58/100/98/96/97`）12 项与发布后定向（`09/10/41/78/401/315/294/295/296/332/149/268/58` 13 项、`349/276/114/142` 4 项）全 PASS（报告 `20270101-181746`、`20270101-182309`、`20270101-182542`）；按约定不进行全量回归测试；`release/0.8.181/v1/` stamp `20270101-1818` `REPRODUCIBLE`，tar 581052 B md5 `4e9cb724912dfcc6f09f1ac95cbd1c87`、`.tar.gz.md5` 33 B md5 `e1bff38424567c281149ef897b30eb54`、zip 707905 B md5 `7f7125cf5b46ad6924f96ac00a0c11c5`、`.zip.md5` 33 B md5 `b64bb992e6047428d02829c721f1597e`、`filelist.json` 294 B md5 `ecd62b41d2b91006097141f82ee83c77`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `NpxVbTln9oZ4oox4KfccoPgP63e`、tar.md5 `IFmKbazZuoOpR4xXs4wc72Bn62b`、zip `MNEHbKuOzoqRKSx4c1TcRj7H6Oe`、zip.md5 `L4HJbUhBgoBsQ3xqf7VcaeKc6jf`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.181；已推送 GitHub。
- 2027-01-01：完成第二十八轮静态流程审查并按建议修复（待发布 v0.8.182）：壁纸同步降级分支异常后状态卡死与任务 scope 泄漏：`menus/update_wallpaper.lua` 在 `Subproc.available()` 为 false 或 `Subproc.start` 失败时进入兜底分支，直接执行凭据同步与 `Sync:sync{ timeout = 20 }`，未捕获异常；`Sync:sync` 抛错后外层 `backend.runQuiet` 只关闭进度条和遮罩，不会调用 `finish`，导致 `self._wallpaper_syncing` 永久保持 true、task_scope 未关闭且后续壁纸同步被「正在同步」拦截。现改用 `local ok, res, raw_err = guard(function() ... return Sync:sync{ timeout = 20 } end)` 捕获整个降级同步流程，成功/失败结果与异常统一走 `finish` 收尾（异常时传递可读 `raw_err`），保证状态复位、scope 关闭并允许重试（2.4/4.3/I12）。新增 TC-402（静态契约 + luajit 运行态抛错/重试/成功三场景），更新 `tests/CASE_INDEX.md`，更新 `tests/baseline.json`（生产 Lua 166 文件 / 43680 行，baseline 43680、ceiling 43703）。
- 2027-01-01：第二十八轮审查修复发布 v0.8.182：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-402，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43680 行（baseline 43680、ceiling 43703）；lint、预发布定向（`402/382/381/215/220/313/09/78/58/296/294/100`）12 项全 PASS（报告 `20270101-190847`），发布后定向（`09/10/41/78/402/382/381/215/220/313/296/294/332/349/276/114/142/58`）18 项全 PASS（报告 `20270101-191200`）；按约定不进行全量回归测试；`release/0.8.182/v1/` stamp `20270101-1911` `REPRODUCIBLE`，tar 581086 B md5 `652a2cfb47375f043c28d7111d6a0706`、`.tar.gz.md5` 33 B md5 `fb12238b294cb79f2f297feb75c0e5cd`、zip 707951 B md5 `d3eb9130c8cb4571cbe6d46f7f4b07f0`、`.zip.md5` 33 B md5 `e57a7823d34148a217cc3095b6941431`、`filelist.json` 294 B md5 `5b521ca9da8037d4f2515aa6f2283fe0`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `PWYHbCq6NoqQ22xzqy7cdbwC6kg`、tar.md5 `JOmHbXrqIocZnkxtkpLckWyR6af`、zip `PhavbOnJ6oF0E8xJoSpctLYE6uQ`、zip.md5 `XhkVbZvq3oVlncxk6omc1ebo6Q0`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.182；已推送 GitHub。
- 2027-01-01：完成第二十九轮静态流程审查并按建议修复（待发布 v0.8.183）：401 自动重登成功后重试请求仍携带旧 URL accessToken：`net/client_http.lua` 的 `_request` 在收到 401/鉴权失败后调用 `_reauthorize()` 更新 `self.accessToken` 与请求头，但原请求 `url` 由 `apiUrl` 生成时已带 `accessToken=<旧 token>` 查询参数；重试 `once(timeout)` 继续使用旧 URL，后端若以查询参数鉴权会再次返回 401，导致自动重登一次后请求仍失败。现新增 `replace_access_token(url, token)`，在重登成功后把 URL 首个 `accessToken=` 参数按新 token 重新 urlencode 替换后再重试，保留其他查询参数。新增 TC-403（静态契约 + luajit 运行态：旧 token 首请求 401 → 登录 POST 换新 token → 重试 URL/请求头均更新且其余参数保留），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43687 行，baseline 43687、ceiling 43710）。
- 2027-01-01：第二十九轮审查修复发布 v0.8.183：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-403，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43687 行（baseline 43687、ceiling 43710）；lint、预发布定向（`403/09/78/294/293/377`）6 项全 PASS（报告 `20270101-193845`），发布后定向（`403/09/10/41/78/294/293/377/58`）9 项全 PASS（报告 `20270101-200052`）；按约定不进行全量回归测试；`release/0.8.183/v1/` stamp `20270101-1939` `REPRODUCIBLE`，tar 581180 B md5 `032c25e2f21aaac85c80f14e83ac40aa`、`.tar.gz.md5` 33 B md5 `4a732dc05ccb56be6b2879033988615b`、zip 708038 B md5 `3cef9d52819fbc73a335311124e519ab`、`.zip.md5` 33 B md5 `284d6c35fc294e7e2158ff32bff59466`、`filelist.json` 294 B md5 `2c807c06c91305ae59f2151f4ca3e2a0`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `Ni7ObeBWnozK6Ix5ZJ1cxB8T6gc`、tar.md5 `Sk2sbK8A5oFJVpxviYucg8KG6gf`、zip `QgJNbsyfmoPyZ0xiCKCc0ZeA6Le`、zip.md5 `LZN0bmMeUoBIAYxywsFcI6Gt6Kb`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.183；已推送 GitHub。
- 2027-01-01：完成第三十轮静态流程审查并按建议修复（待发布 v0.8.184）：地址管理拒绝合法方括号 IPv6 地址：`menus/server.lua` 的 `split_address` 仅按 `^([^:]+):(%d+)$` / `^([^:]+)$` 拆分主机端口，输入 `http://[2001:db8::1]:7777/api` 或 `https://[::1]/reader` 时冒号导致 host 被解析为空串，`applyServerAddress` 误报「后端地址是空的」；而 `net/backend_probe.lua` 的 `Probe.parse` 已支持方括号 IPv6，地址校验也允许 `[]:`（4.2/4.4/I12）。现优先匹配方括号 IPv6 带端口与无端口两种形式，再回退现有 IPv4/域名逻辑，保存与回显均保留方括号主机和原路径，保证生成 URL 合法。新增 TC-404（静态契约 + luajit 运行态：IPv6 拆分、保存重建、草稿同步、回显与 IPv4 回归），更新 `tests/CASE_INDEX.md`；`tests/baseline.json` 更新为生产 Lua 166 文件 / 43692 行（baseline 43692、ceiling 43715）。
- 2027-01-01：第三十轮审查修复发布 v0.8.184：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-404，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43692 行（baseline 43692、ceiling 43715）；lint PASS，预发布定向（`404/173/09/58`）4 项全 PASS（报告 `20270101-204044`），发布后定向（`404/173/09/10/41/78/58`）7 项全 PASS（报告 `20270101-204210`）；按约定不进行全量回归测试；`release/0.8.184/v1/` stamp `20270101-2041` `REPRODUCIBLE`，tar 581192 B md5 `131b1287b8786888d653b9c4eaa50db3`、`.tar.gz.md5` 33 B md5 `02b1cbe3e6a2ea9685de3f125c40f51e`、zip 708073 B md5 `c45fe909bcfa3f5dd65b3ef4d7fe1397`、`.zip.md5` 33 B md5 `ef76a6364787790ad2196ba32aa46395`、`filelist.json` 294 B md5 `630a6c4eea16676b581a0da7f590a49a`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `A3tibI6k5o22jtx1epdcSTC66Tc`、tar.md5 `JeXMbQ6baowZxgxPortcO0Uc6dc`、zip `VuSAbjuEhoFhchx41TGcfd8U6Ht`、zip.md5 `OUVDb5mZfoBOuSx7C7bcIsem6Rg`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.184；已推送 GitHub。
- 2027-01-01：第三十一轮静态审查修复 v0.8.185：复查缓存管理异步任务收口发现 `xread/menus/cache.lua` 的 `refreshUsageAsync` 与 `triggerQuotaTrim` 忽略 `backend.clientTask` 返回值/回调失败；异步被禁用、后台子进程不可用或子任务失败时，容量统计永久停在「正在统计…」，漫画缓存调低额度后未实际回收却提示已后台回收。最小修复为统计失败退回本地 `computeUsage()`，回收在未创建任务（非 unavailable）或子任务失败时退回当前线程 `ComicCache.trimGlobal(...)` 并刷新；正常路径不变。新增 TC-405（静态契约 + luajit 语法），更新 CASE_INDEX，baseline 43708/43731，lint PASS。
- 2027-01-01：第三十一轮审查修复发布 v0.8.185：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-405，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43708 行（baseline 43708、ceiling 43731）；lint PASS，预发布定向（`405/394/393/09/58`）5 项全 PASS（报告 `20270101-211738`），发布后定向（`405/394/393/09/10/41/78/58`）8 项全 PASS（报告 `20270101-212734`）；按约定不进行全量回归测试；`release/0.8.185/v1/` stamp `20270101-2124` `REPRODUCIBLE`，tar 581443 B md5 `532ca326bd14caec51a71dc39a97a895`、`.tar.gz.md5` 33 B md5 `9d91e8f0a4930693d8ea3ed3e009757a`、zip 708327 B md5 `cb96d59e21c54ed5fc2bca28dc0f2cc1`、`.zip.md5` 33 B md5 `e91a8fd896597661c013840956d24730`、`filelist.json` 294 B md5 `511e83644613da6ce0c72c622abd5196`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `OSsbb5c6iooTZFxMO5PcT8mn6Pb`、tar.md5 `M0DKbi4dloH0gTxslFHcFMcf6Y3`、zip `Q7D2blEf7oS9ecxzDGDc0vtj6hh`、zip.md5 `TcO8bJa6bozZIFxuOhLcRuOm6iQ`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.185；已推送 GitHub。
- 2027-01-01：完成第三十二轮静态流程审查并按建议修复（待发布 v0.8.186）：本地书架删除 EPUB 失败时误删随书封面：`quick/local_books.lua` 的 `confirmDeleteLocalBook` 在 `os.remove` 返回失败（`removed ~= true`）时仍无条件执行 `localCoverOf(path)` 并删除 `.cover.png`，导致删除失败、EPUB 仍保留时封面先被删掉，书卡片封面丢失且不可恢复；现仅在 `removed` 为 true 时清理随书封面，删除失败保留封面并继续提示「删除失败」（3.1/3.2/I12）。新增 TC-406（静态契约 + luajit 运行态：EPUB 删除失败时封面保留且提示删除失败、删除成功时 EPUB 与封面一起清理），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43712 行，baseline 43712、ceiling 43735）。
- 2027-01-01：第三十二轮审查修复发布 v0.8.186：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-406，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43712 行（baseline 43712、ceiling 43735）；lint PASS，预发布定向（`406/60/266/267/09/78/58`）7 项全 PASS（报告 `20270101-214657`），发布后定向（`406/60/266/267/09/10/41/78/58`）9 项全 PASS（报告 `20270101-214834`）；按约定不进行全量回归测试；`release/0.8.186/v1/` stamp `20270101-2148` `REPRODUCIBLE`，tar 581494 B md5 `70a8646f5aa3e8c11f85e98223aa7c72`、`.tar.gz.md5` 33 B md5 `1600601d4878a532bc01f0caa3f4ef67`、zip 708377 B md5 `c2c46ee7f410969a4ed13cd785ecc6b0`、`.zip.md5` 33 B md5 `5194bd5c6142e0dcdac1ca01fd6e871c`、`filelist.json` 294 B md5 `fbc27c96db32fc3b7861e345b25ece07`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `N4pJbrGIEorrx9xJrpzcwfV96k0`、tar.md5 `Xg5ZbW8IPo4AcUxN5W1c5RbN6Rf`、zip `Lqt4bdpEsojfXXxdydbcPhxo6Wy`、zip.md5 `Y3PObt1suoF0VFxNto8ctM4V6be`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.186；已推送 GitHub。
- 2027-01-01：完成第三十三轮静态流程审查并按建议修复（待发布 v0.8.187）：整书下载进度取消与 UI 异常降级失效：`feature/cache/download.lua` 的 `_doDownloadBook` 将 `Err.safe` 多返回值用表包装后只取 `ui_res[1]`；按 `Err.safe` 契约成功返回 `(true, 返回值)`、失败返回 `(false, err_id, text)`，因此 `ProgressToast.update` 返回 `{ go = false }` 时永远无法被识别，用户点进度框取消后仍继续等待下载；UI 刷新抛错时首值 `false` 也非 nil，`ui_dead` 永不置位导致每轮重复抛错。现改为 `local ok_ui, box = Err.safe(...)` 按契约解包：`not ok_ui` 时置 `ui_dead` 并走 `yield_slice` 等待子进程，`box.go == false` 时置 `user_aborted` 立即中止、回收子进程并提示「已取消下载」。新增 TC-407（静态契约 + luajit 运行态：进度回调返回 false 时中止、kill 子进程、提示取消且不弹失败；UI 抛错后只调用一次 update 并降级让出），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43711 行，baseline 43711、ceiling 43734）。
- 2027-01-01：第三十三轮审查修复发布 v0.8.187：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-407，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43711 行（baseline 43711、ceiling 43734）；lint PASS，预发布定向（`407/84/365/378/362/09/58`）7 项全 PASS（报告 `20270101-221416`），发布后定向（`407/84/365/378/362/09/10/41/78/58`）10 项全 PASS（报告 `20270101-221602`）；按约定不进行全量回归测试；`release/0.8.187/v1/` stamp `20270101-2215` `REPRODUCIBLE`，tar 581484 B md5 `d2a12087d4ad1337f0e709ba337e06dc`、`.tar.gz.md5` 33 B md5 `20ee64a64de984893f24a638b967093a`、zip 708363 B md5 `fe6688470ebaeafcd79a7331062dccdb`、`.zip.md5` 33 B md5 `613b9b3c932abe22b08c4e542a80f281`、`filelist.json` 294 B md5 `881cf3d71ea155bb0b52dcbe939d78c7`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `BIbibXdKoozmp3xvLFbcy0Ac6Qc`、tar.md5 `FirVbSTUDoD9RNx6WM0cqaC867c`、zip `JbNobhwxeoBn2nxK8JzcHdtX6Fe`、zip.md5 `NKqGbwjN5oxYO5xekbucqIZB6ac`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.187；已推送 GitHub。
- 2027-01-01：完成真机反馈三问题修复（待发布 v0.8.188）：① 删除当前 hero 后简介补全迟到回写：`home/hero_info.lua` 简介回调无条件 `M.build` 并 `update_hero`，删除书后旧书带棋盘格封面回刷首页；现新增 `hero_still_valid` 校验仍在本地书架且仍为当前首页 hero，不满足丢弃；新增 `clean_author` 逐条去除 `作者:`/`作者：`/`作者·`/`作者 ` 前缀（2.4/5.1/I12）。② 空目录书打开后书架不置顶且无正文：`cache/meta_cache.lua` 新增 `touchShelfBook` 打开即置顶并 `order_dirty/order_dirty_at` + `notifyOrderDirty`，`session/open_book.lua` 打开时调用；`net/client.lua` 的 `getChapterList` 补传 `bookSourceUrl=book.origin` 并展开章节 URL 的 `@get:{key}` 宏；`open_book.lua` 目录为空时按同域启用文字源回退（最多 6 个，优先 api 源），写回本地 `origin/originName`，父进程 `_adoptAltSource` 采纳并异步 `setBookSource`；`replaceShelfBook` 支持 `originName`（4.4/6.1/I12）。③ 服务端已不存在书删除失败：`net/client.lua` 新增 `is_absent_shelf_msg`，`deleteBook` 对 HTTP 400/`isSuccess=false` 的“书架书籍不存在/书籍不存在/未加入书架”返回成功（幂等），`saveBookProgress` 吸收“书籍未加入书架”返回 `accepted=false,deleted=true`，本地删除流程继续清理并刷新不再 `restore_once`（3.1/4.4/I12）。新增 TC-408（静态契约 + luajit 运行态 touchShelfBook/备用源写回），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43930 行，baseline 43930、ceiling 43953）。
- 2027-01-01：真机反馈三问题修复发布 v0.8.188：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-408，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43930 行（baseline 43930、ceiling 43953）；lint PASS，预发布定向（`408/384/390/396/407/09/294/296`）8 项全 PASS（报告 `20270101-230308`），发布后定向（`408/384/390/396/407/09/10/41/78/58/294/296`）12 项全 PASS（报告 `20270101-230834`）；按约定不进行全量回归测试；`release/0.8.188/v1/` stamp `20270101-2303` `REPRODUCIBLE`，tar 584039 B md5 `ffcdec0e91f5f41b2bdee14dacf86e70`、`.tar.gz.md5` 33 B md5 `f3968452e120ec5ac0d45baef080badd`、zip 711016 B md5 `2e173fdebeda568cc9a24a46d6ddf9e7`、`.zip.md5` 33 B md5 `7ec6f6fb6d84e1f9e12485f9b96df56c`、`filelist.json` 294 B md5 `66459e211b2dc8bd1912f8c4680dab2e`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `ALwNb8ZmLo7l6ixxUq9cklOs6ge`、tar.md5 `M1tybGqRXoPpGjxbGgzcjsan6mb`、zip `DHwpbXT28oIPm1xtSpWc2qfL6sg`、zip.md5 `NonnbvwCJouFrjx71mQcZXIc6Fc`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.188；本轮未要求推送 GitHub。
- 2027-01-01：完成真机反馈“首页删除后 hero 与书架首本残留到翻页才消失”修复（待发布 v0.8.189）：诊断日志显示删除成功但无 `HomePaint` 刷新；根因为书架曾打开后返回首页时旧书架仍存活在窗口栈下层，`feature/cache/remove.lua` 的 `_refreshShelvesAfterRemove` 仅凭 `self._shelf_view and not _miu_closed` 就刷新书架并提前 `return`，首页刷新被隐藏书架劫持；同时 `feature/feature_home.lua` 的 `rebuildHomeNow`/`refreshHomeIfOpen` 也被存活旧书架拦截。现 `remove.lua` 新增 `stack_pos` 比较首页/书架在 `UIManager._window_stack` 的位置，仅书架在顶层时刷新书架，否则重建首页；`home/home_screen.lua` 新增 `shelfCoversHome` 按窗口栈判断书架是否盖住首页，`feature_home.lua` 改用它放行被首页盖住的旧书架（2.4/5.1/I12）。新增 TC-409（静态契约 + luajit 运行态 4 场景：首页在顶、书架在顶、书架残留不在栈、仅书架），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 43962 行，baseline 43962、ceiling 43985）。
- 2027-01-01：首页删除后即时刷新修复发布 v0.8.189：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-409，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 43962 行（baseline 43962、ceiling 43985）；lint PASS，预发布定向（`409/408/396/384/09/294/296/292/78/58`）10 项全 PASS（报告 `20270101-233558`），发布后定向（`409/408/384/390/396/407/09/10/41/78/58/292/294/296`）14 项全 PASS（报告 `20270101-233807`）；按约定不进行全量回归测试；`release/0.8.189/v1/` stamp `20270101-2337` `REPRODUCIBLE`，tar 584705 B md5 `3f02f62541a16cc0713cd22a263d963c`、`.tar.gz.md5` 33 B md5 `b544f3242e2afea4328afca5413b688b`、zip 711665 B md5 `43f7531c28be4f2e8373b85114eab011`、`.zip.md5` 33 B md5 `43664cbf5219560587d98419d20cb26b`、`filelist.json` 294 B md5 `971c7a572cd4c94d26d64279a39595d7`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `PNtCb1loOob6A4xpoRhcQu7y6ub`、tar.md5 `Mh7SbxcuYoh872xfbE0cMu0960d`、zip `ZFnEbwuXyoyFUGxP7KCcKJzu6yh`、zip.md5 `T7lubqnbyo1QJixFOWpcUGcc6vb`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.189；本轮未要求推送 GitHub。
- 2027-01-02：完成打开/删除书籍全流程同步与正文删除按钮禁用修复（待发布 v0.8.190）：① 打开流程：`main.lua` RUNTIME_FIELDS 共享 `_last_open_book_url`；`open_book.lua` 打开时清理删除防重标记并置顶本地书架；`home_screen.lua` 的 `isHomeStale` 补 Hero 被删、书架清空、`shelf_total` 变化；`close.lua` / `shelf_ui.lua` 返回首页按最新缓存原位刷新 Hero+书架、返回书架保留页码重读缓存，删除最后一本后返回转空首页（2.4/5.1/I12）。② 删除流程：`feature/cache/remove.lua` 按书 key 维护 `_remove_inflight` / `_deleted_books`，`removeBookFlow`、`_confirmRemoveBook`、`_doRemoveBook` 全链路防重复弹框与重复 `cache.remove`；成功后清 `last_book_url`、通知工具栏并刷新，失败恢复并释放状态；正文打开时删除不弹窗/不刷新被压住视图；空书架/首页统一 `showEmptyHome`（3.1/4.4/I12）。③ 正文删除按钮：`reader/quick_panel.lua` 删除动作按 `isBookDeleted/isBookRemoving` 设 `enabled=false` 置灰不可点，`reader/reader_toolbar_ui.lua` 新增 `refreshRemoveAction`（2.4/5.1/I12）。新增 TC-410、TC-411，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 44176 行，baseline 44176、ceiling 44199）。
- 2027-01-02：打开/删除书籍全流程同步发布 v0.8.190：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-410、TC-411，更新 CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 44176 行（baseline 44176、ceiling 44199）；lint PASS，预发布定向 20 项全 PASS（报告 `20270102-001550`），发布后定向 12 项全 PASS（报告 `20270102-002058`）；按约定不进行全量回归测试；`release/0.8.190/v1/` stamp `20270102-0017` `REPRODUCIBLE`，tar 587005 B md5 `508a3535a41fe39eeddfa3993fec8a0e`、`.tar.gz.md5` 33 B md5 `f6e2cfab9b385abb3d47653521bf1d25`、zip 713929 B md5 `60afcc231d4f77b47d9d5e33b8b96961`、`.zip.md5` 33 B md5 `8a4e4be3b8cacedd411bf596cb7213ad`、`filelist.json` 294 B md5 `3fd4e422e1145dfae4d5542fd8a60989`；NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件上传回拉 `DRIVE_MATCH`（tar `TNO1b6puOoGPnoxBzezcuTAK6ub`、tar.md5 `XU78bmAB8obq79xnCLncDdXr6Kh`、zip `OV2RbNEkxoZFPUxkN7ccCX2O6lb`、zip.md5 `HRTlbaqz5oqrjUxVdVJcM79061d`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin` 已更新为 0.8.190；本轮未要求推送 GitHub。
- 2027-01-02：完成真机反馈两项修复（待发布 v0.8.191）：① 三段式弹窗底部按钮点击黑底白字按压反馈消失：`uikit/ui_common.lua` 的 `CardButton:setPressed` 自 v0.8.139 移除强制重绘后，确认类按钮同步关闭弹窗导致按压帧未上屏；现按下时在 `Repaint.setDirty` 后调用 `runtime.UIManager:forceRePaint()`，并更新 TC-357 断言。② 删除后旧书仍在书架/首页且长按旧封面无反应：`meta_cache.lua` 新增 600s 删除墓碑，`putShelf`/`mergeShelf` 统一过滤，`remove.lua` 删除开始立墓碑并在失败/重新上架/清状态时清除，`cache_ops.lua` 对 `isBookDeleted` 旧卡片触发首页/书架自愈刷新且不重复弹框/发请求；新增 TC-412，baseline 更新为 166 文件 / 44237 行（ceiling 44260）。
- 2027-01-02：真机反馈两项修复发布 v0.8.191：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-412 并更新 TC-357、CASE_INDEX；`tests/baseline.json` 当前生产 Lua 166 文件 / 44237 行（baseline 44237、ceiling 44260）；lint PASS，预发布定向 18 项全 PASS（报告 `20270102-005940`），发布后定向 14 项全 PASS（报告 `20270102-010300`）；按约定不进行全量回归测试；`release/0.8.191/v1/`（stamp `20270102-0100`）`REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；已部署 0.8.191，未推送 GitHub。
- 2027-01-02：完成本地阅读·本地书架删除/刷新一致性排查与修复（待发布 v0.8.192）：本地书架每次进入按文件系统重扫、删除不依赖远端书架缓存/墓碑、打开后关闭本地书架并回首页重建，无远端旧快照回填问题；修复 `quick/local_books.lua` 删除确认回调内同步刷新/提示被 sticky 确认框吞掉（改为下一拍刷新与提示，删除失败仅文件仍存在时提示），以及外部已删除文件的残留卡片长按仍弹确认框报失败（改为直接重扫自愈）；新增 TC-413，更新 TC-406 失败用例，baseline 更新为 166 文件 / 44253 行（ceiling 44276）。
- 2027-01-02：本地书架一致性修复发布 v0.8.192：同步更新 `README.md`、`doc/KOPlugin热更新发布说明.md`（飞书回读 MD5 一致）；新增 TC-413 并更新 TC-406、CASE_INDEX；`tests/baseline.json` 生产 Lua 166 文件 / 44253 行（baseline 44253、ceiling 44276）；lint PASS，预发布定向 12 项全 PASS（报告 `20270102-012745`），发布后定向 16 项全 PASS（报告 `20270102-012930`）；按约定不进行全量回归测试；`release/0.8.192/v1/`（stamp `20270102-0129`）`REPRODUCIBLE`，NAS 五件回拉 `NAS_MATCH`，飞书 `koplugin` 五件回拉 `DRIVE_MATCH`；已部署 0.8.192，未推送 GitHub。
- 2027-01-02：完成第三十四轮静态流程审查并按建议修复（待发布 v0.8.193）：删除后短时间内重新加入同一本书被墓碑过滤：`feature/feature_home.lua` 的 `addSearchResultToShelf` 在 `batchBooks` 成功后只清本地书架缓存并重拉合并，未清除删除开始登记在 `meta_cache` 的 `_shelf_deleted` 墓碑与 `cache_ops._deleted_books` 标记；而 `mergeShelf`/`putShelf` 会持续过滤墓碑中的书直到 600s 过期，导致删除后 10 分钟内重新搜索加入同一本书虽然在服务端成功、本地书架和首页却看不到，长按仍被视为已删除旧卡片。现仅在保存成功分支先调用 `cache_ops.clearBookRemovedState(self, r)` 清除墓碑/删除标记，再 `clearShelf` 重拉合并，失败分支保持墓碑不变（3.1/4.4/I12）。新增 TC-414（静态契约 + luajit 运行态：带墓碑本地书架加入已删书成功后调用清状态、墓碑移除且该书回到书架；语法检查），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 44257 行，baseline 44257、ceiling 44280）。
- 2027-01-02：v0.8.193 发布记录：修复 `feature/feature_home.lua` 搜索加入书架成功后未清删除墓碑/标记导致删除后 10 分钟内重加同一本书被过滤的问题（`ok_save` 成功后、`clearShelf` 前调用 `cache_ops.clearBookRemovedState(self, r)`；失败不清）。新增 TC-414（静态+luajit 运行态），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（166 文件 / 44257 行，ceiling 44280）；lint PASS；预发布定向 9 项 PASS（报告 `20270102-022333`），发布构建 `REPRODUCIBLE`（stamp `20270102-0224`），发布后定向 11 项 PASS（报告 `20270102-022525`）；产物 `release/0.8.193/v1/`（tar 587950 B / `1c05190fe28877225b2c109ea42075a5`，zip 714840 B / `0b2e24e8af0e48a9ffd6344ce4e26a57`，filelist 294 B / `b1c8391128941a5be64e3314cb2d13d8`），NAS 五件 `NAS_MATCH`、飞书五件 `DRIVE_MATCH`，部署 0.8.193 与源码一致，README/飞书 README/热更新发布说明已同步。
- 2027-01-02：完成第三十五轮静态流程审查并按建议修复（待发布 v0.8.194）：搜索加入书架成功后先清空整架缓存，拉取失败/离页导致本地书架丢失：`feature/feature_home.lua` 的 `addSearchResultToShelf` 在 `batchBooks` 成功后清除墓碑，随即调用 `meta_cache:clearShelf()` 清空本地书架缓存再异步拉取；若拉取超时、失败、返回空列表或用户在等待期间离开首页使 `fetchShelfAsync` 回调以 `left_scope` 结束，回调不写回，整个本地书架与首页缓存已被清空且无法恢复。现移除成功分支的 `clearShelf()`，保留既有本地书架，仅当拉回非空列表时与当前缓存 `mergeShelf` 合并写回；拉取失败/取消/离页/空列表均保留原缓存（3.1/4.4/I12）。新增 TC-415（静态契约 + luajit 运行态），更新 TC-414 静态断言，更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 44258 行，baseline 44258、ceiling 44281；`feature_home_lines_max` 580→585）。
- 2027-01-02：v0.8.194 发布记录：修复 `feature/feature_home.lua` 搜索加入书架成功后 `clearShelf()` 先清空本地书架导致拉取失败/离页时整架缓存丢失的问题；保留本地缓存并在拉回非空书架后合并写回。新增 TC-415（静态+luajit 运行态），更新 TC-414、`tests/CASE_INDEX.md` 与 `tests/baseline.json`（166 文件 / 44258 行，ceiling 44281，`feature_home_lines_max=585`）；lint PASS；预发布定向 11 项 PASS（报告 `20270102-033022`），发布构建 `REPRODUCIBLE`（stamp `20270102-0331`），发布后定向 13 项 PASS（报告 `20270102-033246`）；产物 `release/0.8.194/v1/`（tar 588035 B / `47cca7039d966018f6455ce4b2305d6b`，zip 714976 B / `fb8f1a899c8fda85e4a6bb08c5aa403b`，filelist 294 B / `a1dc762bc44b2cb66cc3b0c392955dd8`），NAS 五件 `NAS_MATCH`、飞书五件 `DRIVE_MATCH`，部署 0.8.194 与源码一致，README/飞书 README/热更新发布说明已同步，已推送 GitHub main 并核对远端 SHA 一致。
- 2027-01-02：完成第三十六轮静态流程审查并按建议修复（待发布 v0.8.195）：首页「更新」离页后迟到回调重建首页/污染缓存：`feature/feature_home.lua` 的 `buildHomeActions` 更新动作在 `ensureLoginAsync` 回调与 `fetchShelfAsync` 回调中未校验点击时捕获的首页 scope `lscope` 是否仍存活；用户点「更新」后离开首页（打开本地书架/搜索/设置等），清理回调仅复位 `_home_update_pending` 并未阻断在途回调，慢探活/登录返回后仍继续调用 `fetchShelfAsync`，此时当前首页已失效会回退 app scope 继续拉取；成功后写 `meta_cache:putShelf` 并在无正文/书架视图时调用 `home.showHome` 把首页重新盖到当前页面，失败时也会在别的页面弹出「更新失败」卡片。现在这两处入口及 `Err.safe` 内层回调进入前均校验 `lscope` 存活（失效则 `done()` 返回），离页后不再发起拉取、写缓存、重建首页或弹旧提示（5.1/5.2/I12）。新增 TC-416（静态契约 + luajit 运行态：登录回调离页不拉书架/不重建首页并清 pending；拉取在途离页后迟到回调不写缓存/不重建/不弹错），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 44261 行，baseline 44261、ceiling 44284；`feature_home_lines_max` 585→590）。
- 2027-01-02：v0.8.195 发布记录：修复 `feature/feature_home.lua` 首页「更新」在用户离页后迟到登录/书架回调仍继续拉取、写缓存、重建首页或弹旧失败提示的问题；在 `ensureLoginAsync`/`fetchShelfAsync`/`Err.safe("misc","home.update.cb")` 三处入口前校验捕获的首页 scope 存活，失效即 `done()` 返回。新增 TC-416（静态+luajit 运行态），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（166 文件 / 44261 行，ceiling 44284，`feature_home_lines_max=590`）；lint PASS；预发布定向 11 项 PASS（报告 `20270102-044904`），发布构建 `REPRODUCIBLE`（stamp `20270102-0450`），发布后定向 14 项 PASS（报告 `20270102-051147`）；产物 `release/0.8.195/v1/`（tar 588051 B / `0da6ada33fd88d1e296100968b7cfdf9`，zip 714985 B / `7771597631bae0bd2e359bf16c9e2819`，filelist 294 B / `faffc042c402f3a2c060aa162ebdb0a4`），NAS 五件 `NAS_MATCH`、飞书五件 `DRIVE_MATCH`，部署 0.8.195 与源码一致，README/飞书 README/热更新发布说明已同步，已推送 GitHub main 并核对远端 SHA 一致。
- 2027-01-02：完成第三十七轮静态流程审查并按建议修复（待发布 v0.8.196）：连续快速删除多本书时本地缓存清理任务互相覆盖：`xread/feature/cache/remove.lua` 的 `_doRemoveBook` 删除成功后使用固定键 `Idle.schedule("cache.remove_local", ...)` 延后清理章节缓存、元数据章节、本地缓存文件与封面；`Idle.schedule` 相同 key 会替换前一回调，用户在空闲窗口（quiet 1s / max_wait 6s）内连续删除两本及以上书时，仅最后一本的清理任务会执行，前一本的章节缓存、缓存文件与封面残留，造成本地缓存泄漏且缓存占用统计与实际不符。现改为按书隔离的键 `"cache.remove_local#" .. key`，每本书的清理任务独立保留并全部执行（3.1/3.2/4.3/I12）。新增 TC-417（静态契约 + luajit 运行态：连续删除两本书生成两个不同 Idle key，依次执行后两本书的章节/元数据/缓存文件/封面清理均被调用），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（生产 Lua 166 文件 / 44262 行，baseline 44262、ceiling 44285）。
- 2027-01-02：v0.8.196 发布记录：修复 `feature/cache/remove.lua` 删除成功后固定 Idle key 导致连续快速删除多本书时本地缓存清理互相覆盖的问题，改为按书 key 隔离；新增 TC-417（静态+luajit 运行态），更新 `tests/CASE_INDEX.md` 与 `tests/baseline.json`（166 文件 / 44262 行，ceiling 44285）；lint PASS；预发布定向 11 项 PASS（报告 `20270102-052506`），发布构建 `REPRODUCIBLE`（stamp `20270102-0526`），发布后定向 13 项 PASS（报告 `20270102-052700`）；产物 `release/0.8.196/v1/`（tar 588182 B / `8ddc50b9313e5245dfce424cad6d66a3`，zip 715091 B / `0de20e6686b4428b3978899d010d79e2`，filelist 294 B / `7fed7fdf043cd5763a52e3daabf91c87`），NAS 五件 `NAS_MATCH`、飞书五件 `DRIVE_MATCH`，部署 0.8.196 与源码一致，README/飞书 README/热更新发布说明已同步，已推送 GitHub main并核对远端 SHA 一致。
