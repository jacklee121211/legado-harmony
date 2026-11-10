import { iap } from '@kit.IAPKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { VipManager } from './VipManager';

/**
 * IAP 接入层（2026-09-28 阶段2）。
 *
 * ── 契约（官方文档 + SDK 声明取证）──────────────────────────────────────
 * · 商品：`miaoyue_vip_permanent`（AGC 非消耗型商品，**永久**）。
 *   ⚠️ **价格只存在于 AGC 商品配置里**，代码不自持价格；
 *   自绘价格牌用 `queryPriceText()` 取 AGC 真价（改价无需发版）。
 *   —— `@hms.core.iap.d.ts`：ProductType.NONCONSUMABLE / PurchaseQueryType.CURRENT_ENTITLEMENT
 * · VIP 事实源 = `queryPurchases(CURRENT_ENTITLEMENT)`（已购非消耗型商品清单，
 *   按设备上的华为账号记账），本地 Preferences 仅缓存（VipManager）。
 * · 购买 = `createPurchase` 拉收银台；返回 PRODUCT_OWNED（1001860051）表示已拥有。
 * · 发货确认 = `finishPurchase`（非消耗型在 finishStatus ≠ 1 时补确认；
 *   官方《确保权益发放》：应用启动/PRODUCT_OWNED/SYSTEM_ERROR 时检查已购未发货）。
 *
 * ── 沙盒测试 ────────────────────────────────────────────────────────────
 * debug 签名包 + 沙盒测试账号（AGC→运营→沙盒测试）即可走通购买，不产生真实订单
 * （官方《沙盒测试》：商品草稿/待提交状态下即可调测）。
 */

/** PurchaseData（JSON 字符串）——只取用到的字段（SDK：CreatePurchaseResult.purchaseData） */
interface PurchaseDataLite {
  jwsPurchaseOrder?: string;
}

/** PurchaseOrderPayload（JWS payload 解码后）——只取用到的字段 */
interface OrderPayloadLite {
  productId?: string;
  purchaseToken?: string;
  purchaseOrderId?: string;
  /** 0 = 未确认发货，1 = 已发货（官方 FinishStatus.FINISHED = 1） */
  finishStatus?: number;
}

export class IapManager {
  /**
   * AGC 显示价进程内缓存（一次成功查询后不再请求，避免命中 `FREQUENT_CALLS` 1001860004）
   */
  private static cachedPrice: string = '';

  /**
   * 查 AGC 上的**商品显示价**（含税，按当前华为账号服务地）—— 给自绘价格牌用。
   *
   * 官方口径（documentId `guides/…/IAP_Kit（应用内支付服务）/开发准备/配置商品信息/配置商品信息`）：
   * 「在客户端调用购买接口时，只需传入此处配置的商品ID和商品类型，IAP Kit会根据用户当前的
   *   账号服务地自动展示对应国家/地区的商品信息（包括商品价格、商品名称等），
   *   **无需开发者处理**因账号所在服务地变动带来的商品价格适配问题。」
   * ⇒ 收银台价 = AGC 配置价；我们自绘的价格牌必须用**同一个值**，否则改价后 UI 就是谎报。
   *
   * 取值为 `Product.localPrice`（SDK：`@since 4.1.0(11)`；同名的 `price` 已
   * `@deprecated since 4.1.0(11) @useinstead iap.Product#localPrice`）。
   *
   * 失败一律返回 `''`（未授权 1001860002 / 未登录 1001860050 / 地区未上架 1001860007 /
   * 网络 1001860005 …），由调用方用 `VipManager.PRICE_FALLBACK` 兜底 —— **绝不抛给 UI**，
   * 也绝不阻塞开通流程。
   */
  static async queryPriceText(context: common.UIAbilityContext): Promise<string> {
    if (IapManager.cachedPrice.length > 0) {
      return IapManager.cachedPrice;
    }
    try {
      const param: iap.QueryProductsParameter = {
        productType: iap.ProductType.NONCONSUMABLE,
        productIds: [VipManager.PRODUCT_ID]
      };
      const list: iap.Product[] = await iap.queryProducts(context, param);
      for (const p of list) {
        if (p.id === VipManager.PRODUCT_ID) {
          const local: string = p.localPrice ?? '';
          if (local.length > 0) {
            IapManager.cachedPrice = local;
            hilog.info(0x0000, 'IAP', `price from AGC: ${local}`);
            return local;
          }
        }
      }
      hilog.warn(0x0000, 'IAP', 'queryProducts returned no localPrice, use fallback');
    } catch (e) {
      const be = e as BusinessError;
      hilog.warn(0x0000, 'IAP', `queryPriceText failed: ${be.code} ${be.message ?? ''}`);
    }
    return '';
  }

  /**
   * 刷新 VIP 状态：查华为服务器已购记录。
   * ⚠️ **只升不降**（2026-09-28）：查询到已购才置 true，查不到**绝不**清除本地位——
   * 沙盒环境 queryPurchases 查不到已发货订单（官方 faqs-iap-5），网络/账号态偶发
   * 异常同理，都不能把已有 VIP 冲掉（否则购买后杀进程重开就掉会员）。
   */
  static async refreshVip(context: common.UIAbilityContext): Promise<void> {
    try {
      const param: iap.QueryPurchasesParameter = {
        productType: iap.ProductType.NONCONSUMABLE,
        queryType: iap.PurchaseQueryType.CURRENT_ENTITLEMENT
      };
      const res: iap.QueryPurchaseResult = await iap.queryPurchases(context, param);
      if (IapManager.listHasProduct(res.purchaseDataList)) {
        VipManager.setVip(true);
      }
    } catch (e) {
      // 查询失败（未登录华为账号/网络异常）保持本地缓存位不变。
    }
  }

  /** 立即开通：拉起 IAP 收银台。返回给 UI 的提示文案；'' = 用户取消，不提示 */
  static async buy(context: common.UIAbilityContext): Promise<string> {
    try {
      const param: iap.PurchaseParameter = {
        productId: VipManager.PRODUCT_ID,
        productType: iap.ProductType.NONCONSUMABLE
      };
      const result: iap.CreatePurchaseResult = await iap.createPurchase(context, param);
      await IapManager.finishIfPending(context, result.purchaseData);
      VipManager.setVip(true);
      return '开通成功！全部会员特权已解锁';
    } catch (err) {
      const be = err as BusinessError;
      if (be.code === 1001860000) {
        // 用户取消收银台 —— 静默
        return '';
      }
      if (be.code === iap.IAPErrorCode.PRODUCT_OWNED) {
        // 已拥有（可能存在已购未确认发货）→ 补发货检查后视为会员
        await IapManager.restorePending(context);
        VipManager.setVip(true);
        return '你已是永久会员';
      }
      if (be.code === iap.IAPErrorCode.APP_NOT_AUTHORIZED) {
        // 1001860002（官方 faqs-iap-11）：IAP 服务开关未开，或当前打包证书的
        // 公钥指纹未配置到 AGC。给用户（开发者自己）可操作的提示。
        return '应用未授权支付：请检查 AGC 的 IAP 服务开关，以及当前签名证书的公钥指纹是否已配置';
      }
      return '开通失败：' + (be.message ?? `错误码 ${be.code}`);
    }
  }

  /** purchaseData 列表里是否包含本商品（逐条解 JWS payload 比对商品 ID） */
  private static listHasProduct(list: string[]): boolean {
    for (const data of list) {
      try {
        const pd = JSON.parse(data) as PurchaseDataLite;
        if (pd.jwsPurchaseOrder && IapManager.decodePayload(pd.jwsPurchaseOrder).indexOf(VipManager.PRODUCT_ID) >= 0) {
          return true;
        }
      } catch (e) {
        // 单条解析失败不影响其余条目
      }
    }
    return false;
  }

  /** 购买成功后补发货确认：finishStatus ≠ 1 时调 finishPurchase（官方《确保权益发放》） */
  private static async finishIfPending(context: common.UIAbilityContext, purchaseData: string): Promise<void> {
    try {
      const pd = JSON.parse(purchaseData) as PurchaseDataLite;
      if (!pd.jwsPurchaseOrder) {
        return;
      }
      const payload = IapManager.parsePayload(pd.jwsPurchaseOrder);
      if (payload !== null && payload.finishStatus !== 1 && payload.purchaseToken && payload.purchaseOrderId) {
        const fp: iap.FinishPurchaseParameter = {
          productType: iap.ProductType.NONCONSUMABLE,
          purchaseToken: payload.purchaseToken,
          purchaseOrderId: payload.purchaseOrderId
        };
        await iap.finishPurchase(context, fp);
      }
    } catch (e) {
      // 补发货失败不阻塞开通（下次启动 refreshVip / PRODUCT_OWNED 路径兜底）
    }
  }

  /** PRODUCT_OWNED 路径：查已购未发货并补 finishPurchase */
  private static async restorePending(context: common.UIAbilityContext): Promise<void> {
    try {
      const param: iap.QueryPurchasesParameter = {
        productType: iap.ProductType.NONCONSUMABLE,
        queryType: iap.PurchaseQueryType.UNFINISHED
      };
      const res: iap.QueryPurchaseResult = await iap.queryPurchases(context, param);
      for (const data of res.purchaseDataList) {
        try {
          const pd = JSON.parse(data) as PurchaseDataLite;
          if (!pd.jwsPurchaseOrder) {
            continue;
          }
          const payload = IapManager.parsePayload(pd.jwsPurchaseOrder);
          if (payload !== null && payload.purchaseToken && payload.purchaseOrderId) {
            const fp: iap.FinishPurchaseParameter = {
              productType: iap.ProductType.NONCONSUMABLE,
              purchaseToken: payload.purchaseToken,
              purchaseOrderId: payload.purchaseOrderId
            };
            await iap.finishPurchase(context, fp);
          }
        } catch (e) {
          // 忽略单条失败
        }
      }
    } catch (e) {
      // 查询失败静默（VIP 位已置 true，不影响权益）
    }
  }

  /** 解 JWS payload → 字符串（base64url；SDK：util.Base64Helper.decodeSync） */
  private static decodePayload(jws: string): string {
    const parts = jws.split('.');
    if (parts.length < 2) {
      return '';
    }
    const b64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
    const buf = new util.Base64Helper().decodeSync(b64);
    return util.TextDecoder.create('utf-8').decodeToString(buf);
  }

  /** 解 JWS payload → 结构化对象（解不出 = null） */
  private static parsePayload(jws: string): OrderPayloadLite | null {
    const s = IapManager.decodePayload(jws);
    if (s.length === 0) {
      return null;
    }
    return JSON.parse(s) as OrderPayloadLite;
  }
}
