import BooksDao from '../../database/dao/BooksDao'
import ReadDailyDao from '../../database/dao/ReadDailyDao'
import { Books } from '../../database/entities/Books'
import bookGroupUtils from './bookGroupUtils'
import toolsUtils from './ToolsUtils'
import bookRename from './BookRename'
import bookCover from './BookCover'
// 2026-12-05：删书时一并删除沙箱里的书文件（需要 fs 与沙箱目录）
import fs from '@ohos.file.fs'
import { common } from '@kit.AbilityKit'
import { AppUtil } from '@pura/harmony-utils'

class booksUtils{
  // ⚠️ 必须**逐个 await**（2026-09-29，审核问题②）：
  // 旧实现 `Ids.forEach(item => BooksDao.isUpdateBookTop(item, isTop))` 裸调不等待 ⇒
  // 本方法 resolve 时写库**尚未完成**，调用方（BookManagePage.manageTop）随即重查列表，
  // 查到的还是旧 isTop ⇒ 表现为"置顶成功后数据未实时更新"。
  async isTopBook(id: number|number[], isTop: boolean): Promise<boolean>{
    let Ids:number[] = toolsUtils.numberArrays(id)
    try {
      for (const item of Ids) {
        await BooksDao.isUpdateBookTop(item, isTop)
      }
      return true
    } catch (e){
      return false
    }
  }
  async addBooks(books: Books){
    books.isJoin = true
    books.bookGroup = books.bookGroup??3 //默认未分组
    // ⚠️ 必须 await：旧实现"裸调 insert 不等待"，调用方 `await addBooks()` 拿不到
    // "已入库"的时点 ⇒ 批量导入后立即刷 UI 查不到新数据（2026-09-24 导入竞态修复）。
    await BooksDao.insert(books)
  }
  //校验当前书籍是否存在书架中
  async isExistBooks(bookUrl?:string,bookName?:string): Promise<boolean>{
    let books: Books[] = await BooksDao.isExistBooks(bookUrl, bookName)
    return books.length > 0
  }
  //更新部分书籍信息
  // 2026-11-03（Ⅳ-1）：必须 await —— 适配器不等待，调用方就无法知道提交完成的时点
  //   （与 addBooks 的 2026-09-24 导入竞态同一类问题）。
  async partialUpdate(books: Books){
    await BooksDao.partialUpdate(books)
  }
  //批量添加
  // 2026-11-04（P4 批 C-12）：`batchAdd` 已删除 —— 全仓零调用点（唯一调用方 `pasteBookImport`
  //   在 P4b 批 C-6 随「导入书单」链一起删掉了）。它本身也是必须消掉的适配器：
  //   直接 `BooksDao.insert()` 直写，绕开 `BooksMutation` 单一写入口。
  /**
   * @author 2008
   * @param id 需要移动的书籍Id
   * @param group 移动到的分组Id
   * updateBooks 书籍批量移动
   */
  async updateBooks(id:number|number[], group:number){
    let BookGroupId: Record<number, number> = {}
    //循环更新
    let bookId:number[] = toolsUtils.numberArrays(id)
    //根据书籍获取旧的分组Id
    BookGroupId = await BooksDao.getBookIdsByGroupId(bookId)

    if (Object.values(BookGroupId).map(o=>o).length === 0){
      await bookGroupUtils.updateAddBookIds(group, bookId)
    } else {
      bookGroupUtils.updateMoveBookIdsByGroupId(BookGroupId)
      //同时将新的书籍Id添加到分组中
      bookGroupUtils.updateAddBookIds(group, bookId)
    }
    //再去更新新的书籍的分组
    // ⚠️ 2026-11-01：原实现是**裸 forEach**（不 await）⇒ 调用方紧接着广播刷新时
    //   写库可能还没提交，界面重查读到旧 `bookGroup`（"移动后卡片共 0 本 / 点进去空白"）。
    //   改为逐个 await。
    for (const item of bookId) {
      await BooksDao.updateBookGroup(item, group)
    }
  }

  async delBooksById(id:number|number[]){
    let BookGroupId: Record<number, number> = {}
    let bookId:number[] = toolsUtils.numberArrays(id)
    // ── 删前取书名（2026-10-05 修 H7，用户口径：「删除算是重置，不再继承」）──────────
    // 以书名为键的存储（阅读进度 / 阅读器设置 / 自定义背景 / 字体覆盖 / 网页同步锚 /
    // 书签 / 浏览历史）都挂在 `BookRename` 的清单里。必须在**删行之前**拿名字，
    // 否则同名重导会继承旧进度与旧设置。
    let names: string[] = []
    // 2026-10-13：删书同时清理**封面文件**，所以要把整行留下来（见本方法末尾）
    let removed: Books[] = []
    try {
      removed = await BooksDao.getBookByIds(bookId)
      names = removed.map((b: Books): string => b.bookName ?? '')
        .filter((n: string): boolean => n !== '')
    } catch (e) {
      console.log('delBooksById: read names failed, ', JSON.stringify(e))
    }
    //根据书籍获取分组Id
    BookGroupId = await BooksDao.getBookIdsByGroupId(bookId)
    if (Object.values(BookGroupId).map(o=>o).length > 0) {
      bookGroupUtils.updateMoveBookIdsByGroupId(BookGroupId)
    }

    // ⚠️ 必须 await：紧接着要用"这些 id 已不在表里"作为封面引用计数的前提
    const deleted: boolean = await BooksDao.deleteBook(bookId)
    if (!deleted) {
      // 2026-11-10：DAO 失败返回 false（内部 catch 吞异常）——抛给调用方，
      // 否则「删除成功」toast 会在根本没删行时弹出来。
      throw new Error('delBooksById: deleteBook failed')
    }
    // 删行之后清理派生数据（失败只记日志，不影响删除本身 —— 本方法无返回值语义）
    for (const n of names) {
      await bookRename.purge(n)
    }
    // ── 阅读时长清理（2026-11-05 修孤儿行）────────────────────────────────
    // readDaily 以 **bookId** 为键（刻意不存书名，防改名级联）⇒ BookRename.purge
    // 清不到它。不接线的话，已删书的秒数仍被 `totals()/buckets*()` 算进总计/柱状图
    // （`ReadDailyDao.purgeBook` 此前全工程零调用；Top10 榜靠 books 现查过滤，其余指标不过滤）。
    for (const b of removed) {
      const id: number = b.id ?? -1
      if (id < 0) {
        continue
      }
      try {
        await ReadDailyDao.purgeBook(id)
      } catch (e) {
        console.log('delBooksById: purge readDaily failed, ' + JSON.stringify(e))
      }
    }
    // ── 封面文件清理（2026-10-13）─────────────────────────────────────────
    // · 自带封面：文件名由**该书**的文件名派生（一书一份）⇒ 直接删；
    // · 自定义封面：批量封面会把**同一个** URI 写给范围内多本书 ⇒ 必须确认没有
    //   别的书还在引用，否则会删出死链（其余书的封面集体变默认封面）。
    // 两步都只动 `<filesDir>/covers/` 下的文件（`BookCover.removeCoverFile` 内有白名单）。
    for (const b of removed) {
      try {
        bookCover.removeCoverFile(b.builtinCoverUrl ?? '')
        const custom: string = b.customCoverUrl ?? ''
        if (custom !== '') {
          const left: number = await BooksDao.countCustomCoverRefsExcluding(custom, bookId)
          if (left === 0) {
            bookCover.removeCoverFile(custom)
          }
        }
      } catch (e) {
        console.log('delBooksById: remove cover file failed, ', JSON.stringify(e))
      }
    }
    // ── 书文件清理（2026-12-05）─────────────────────────────────────────────
    // 此前删书**从不删沙箱里的书文件**：每删一本就留一个打不开的孤儿（大书几十 MB）；
    // 而导入前的重名检查同时看磁盘（`FileHandler.uniqueFileName()`）⇒ 同一个文件再导入
    // 只能叫 `书名 (2)`、`(3)`…（真机实证：删掉 6 本测试书后，沙箱里 6 个书文件原封不动，
    // 再导入全部变成 (2)）。现在删书收尾时一并删掉 —— 只删 App 自己沙箱目录下的文件，
    // 且确认没有别的书还引用它（见 `removeSandboxBookFile`）。
    for (const b of removed) {
      await this.removeSandboxBookFile(b, bookId)
    }
  }

  /** 书文件是否位于 App 自己的沙箱目录下（只删这里的；沙箱外的一律不碰） */
  private isSandboxBookFile(url: string): boolean {
    if (url === undefined || url === null || url === '') {
      return false
    }
    try {
      const dir: string = (AppUtil.getContext() as common.Context).filesDir
      // 必须是 filesDir 下的路径，且不含 `..` 回跳（防止路径拼接绕出沙箱目录）
      return dir.length > 0 && url.startsWith(dir + '/') && url.indexOf('/../') < 0
    } catch (e) {
      return false
    }
  }

  /**
   * 删掉一本书在沙箱里的书文件（删书的收尾，2026-12-05）。
   * 两道闸：① 必须在 App 沙箱目录下；② 没有别的书还引用同一路径（历史同名覆盖可能共用）。
   * 任一步查询失败 ⇒ 不删（宁可留孤儿文件，也不删出死链）。失败只记日志，不影响删书本身。
   */
  private async removeSandboxBookFile(b: Books, deletedIds: number[]): Promise<void> {
    const url: string = b.bookUrl ?? ''
    if (!this.isSandboxBookFile(url)) {
      return
    }
    try {
      if (await BooksDao.countBookUrlRefsExcluding(url, deletedIds) > 0) {
        return
      }
      if (fs.accessSync(url)) {
        fs.unlinkSync(url)
        console.info('delBooksById: removed book file ' + url)
      }
    } catch (e) {
      console.log('delBooksById: remove book file failed, ', JSON.stringify(e))
    }
  }

  async getBookByIds(ids:number|number[]){
    let bookId: number[] = toolsUtils.numberArrays(ids)
    return await BooksDao.getBookByIds(bookId)
  }
  // （2026-10-13 删除 `getOrder()`：「更新排序 / 手动排序」已无 UI 入口，
  //   排序档只剩「最近阅读」一档 ⇒ 这套"标签 → 序号"的映射没有存在意义。
  //   依据：用户 2026-10-01 拍板删除排序下拉弹窗（承接它的 `IndexSearchType`
  //   组件已于 2026-11-04 批 C-18 作为零引用死文件删除）。
  //   `BooksDao.search/searchPage` 已改为直接判 `order !== undefined`。）
}
let booksUtil = new booksUtils();
export default booksUtil as booksUtils;