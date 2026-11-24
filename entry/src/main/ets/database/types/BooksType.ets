/**
 * @author 2008
 * @datetime 2024/7/23 11:02
 * @className: BooksType
 */
/**
 * 书籍可见性域（2026-11-10 架构整改）。
 *
 * · `normal`      —— 正常书架：`hide=0` 且不在隐藏分组子树（**默认值**，非书架页面/内部查询都用它）；
 * · `privacy`     —— 隐私域：`hide=1` 或隐藏分组子树（仅书架宿主在 privacyModeOn 时显式传）；
 * · `privacyRoot` —— 隐私根（分组树顶）专用：只列「单独隐藏」的书
 *                   （`hide=1` 且不在隐藏分组子树）。隐藏分组里的书由该分组的
 *                   卡片/分组页承载，不得在根平铺（2026-11-10 真机验收修正）；
 * · `all`     —— 不做任何隐藏过滤（仅内部**写操作/回滚快照/移动解散**用，禁止用于展示）。
 *
 * ⚠️ 这是「显式参数」而不是 DAO 里读 AppStorage：域作用域必须由调用点声明，
 *   否则"我的"统计、WiFi 传书、GroupMutation 回滚快照都会被动切到隐私域。
 */
export type BookScope = 'normal' | 'privacy' | 'privacyRoot' | 'all'

export interface BooksTypeSearchParams {
  // 搜索关键词书源名称/书籍名称/author
  searchKey?: string,
  // 源类型 0 小说；1 漫画；2 有声书；
  type?: number,
  //分组
  bookGroup?: number,
  /** 可见性域（不传 = normal；见 `BookScope` 注释） */
  scope?: BookScope,
  /**
   * 旧排序参数（2026-10-19 起为**兼容保留**）。
   *
   * 语义仍是"是否指定了排序"：传了 = 最近阅读；不传 = 导入时间。
   * 新增的 `sortKey` / `sortDir` 优先于它（见 `BooksDao.buildOrderByClause` 调用处），
   * 保留它是为了让既有调用点（搜索、新书入架等只传部分字段的地方）不必全改。
   */
  order?: string,
  /**
   * 排序档位（2026-10-19 新增，需求第 6 条）。
   *
   * 取值与 `common/utils/ShelfPrefs.ets` 的 `SortKey` 枚举一致：
   *   0 = 首字母 / 1 = 导入时间 / 2 = 最近阅读 / 3 = 格式 / 4 = 文件大小。
   * ⚠️ 这里用 `number` 而不是 import 那个枚举：DAO 层不应反向依赖 UI 偏好层
   *    （避免 database → common/utils/ShelfPrefs 的循环依赖）。
   */
  sortKey?: number,
  /** 排序方向：0 = 升序（↑），1 = 降序（↓）。与 `SortDir` 枚举一致 */
  sortDir?: number
}