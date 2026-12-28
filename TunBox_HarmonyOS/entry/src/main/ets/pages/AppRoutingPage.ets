import { router, promptAction , LengthMetrics} from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { Ui } from '../theme/UiTokens';
import { TunBoxColors, TunBoxGeometry, TunBoxMotion } from '../theme/TunBoxTokens';
import { TopNavBar } from '../components/TopNavBar';
import { AppSettings } from '../commons/models/AppSettings';
import { AppRoutingCustomApp, AppRoutingEntry, AppRoutingPolicy, AppRoutingRuntime } from '../commons/services/AppRoutingPolicy';
import { ConnEvent, ConnEventKind, ConnectionEvents } from '../commons/services/ConnectionEvents';
import { isBusyState } from '../commons/services/connection/ConnState';
import { SettingsService } from '../commons/services/SettingsService';
import { ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';

class RoutingRow {
  bundleName: string = '';
  label: string = '';
  source: string = '';
  selected: boolean = false;
  searchOnly: boolean = false;
  aliases: string[] = [];
  searchRank: number = 0;
}

@CustomDialog
struct RoutingSaveDialog {
  controller?: CustomDialogController;
  @StorageLink('theme_revision') themeRevision: number = 0;
  summary: string = '';
  onConfirm: (applyNow: boolean) => void = () => {};

  private confirm(applyNow: boolean): void {
    this.controller?.close();
    this.onConfirm(applyNow);
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('保存应用分流')
          .fontSize(19).fontWeight(FontWeight.Bold).layoutWeight(1)
          .fontColor(Ui.textPrimaryFor(this.themeRevision))
        Button('取消').height(44).padding({ left: 10, right: 10 }).fontSize(13)
          .fontColor(Ui.textSecondaryFor(this.themeRevision)).backgroundColor(Color.Transparent)
          .onClick(() => this.controller?.close())
      }.width('100%')

      Text(this.summary).fontSize(14).lineHeight(21).width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .fontColor(Ui.textPrimaryFor(this.themeRevision))
        .backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision)).borderRadius(12)
      Text('立即应用会在 VPN 已连接时重连，网络可能短暂中断。')
        .fontSize(12).lineHeight(18).width('100%')
        .fontColor(Ui.textSecondaryFor(this.themeRevision))

      Button('保存并立即应用').width('100%').height(46).fontSize(15).fontWeight(FontWeight.Bold)
        .fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision)).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
        .borderRadius(14).onClick(() => this.confirm(true))
      Button('保存，下次连接生效').width('100%').height(44).fontSize(14)
        .fontColor(TunBoxColors.primaryFor(this.themeRevision))
        .backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
        .borderRadius(14).onClick(() => this.confirm(false))
    }
    .width('100%').padding({ left: 18, right: 18, top: 10, bottom: 16 })
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision)).borderRadius(24)
    .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
  }
}

@CustomDialog
struct RoutingInputDialog {
  controller?: CustomDialogController;
  /** 仅供配色 token 登记重绘依赖（2026-10-28 真机取证） */
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State label: string = '';
  @State packages: string = '';
  @State inputMode: string = 'search';
  @State query: string = '';
  @State suggestions: PresetApp[] = [];
  @State chosenApp: PresetApp | null = null;
  onAdd: (packages: string, label: string) => boolean = () => false;

  private updateSearch(value: string): void {
    this.query = value;
    this.chosenApp = null;
    this.suggestions = findCatalogApps(value);
  }

  private submit(): void {
    if (!this.canAdd()) { return; }
    if (this.inputMode === 'search') {
      const chosen = this.chosenApp;
      if (chosen !== null && this.onAdd(chosen.bundleName, chosen.label)) { this.controller?.close(); }
    } else if (this.onAdd(this.packages, this.label)) {
      this.controller?.close();
    }
  }

  /** 实时解析：一行「名称|包名」也算一条；只填包名时用名称备注兜底。 */
  private entries(): AppRoutingEntry[] {
    return AppRoutingPolicy.parseEntries(this.packages, this.label);
  }

  private errorText(): string {
    if (this.packages.trim().length === 0) { return ''; }
    return AppRoutingPolicy.entriesError(this.entries());
  }

  private canAdd(): boolean {
    return this.inputMode === 'search' ? this.chosenApp !== null
      : this.errorText().length === 0 && this.entries().length > 0;
  }

  private previewText(): string {
    const entries = this.entries();
    const parts: string[] = [];
    for (const entry of entries) {
      parts.push((entry.label.length > 0 ? entry.label + ' · ' : '') + entry.bundleName);
    }
    return `已识别 ${entries.length} 项：` + parts.join('；');
  }

  @Builder
  InputModeButton(mode: string, label: string) {
    Button(label).layoutWeight(1).height(38).fontSize(13)
      .backgroundColor(this.inputMode === mode ? TunBoxColors.primaryLightFor(this.themeRevision) : Color.Transparent)
      .fontColor(this.inputMode === mode ? TunBoxColors.primaryFor(this.themeRevision) : Ui.textSecondaryFor(this.themeRevision))
      .accessibilityText(this.inputMode === mode ? label + '，已选中' : label)
      .onClick(() => { this.inputMode = mode; })
  }

  @Builder
  SuggestionRow(app: PresetApp) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text(app.label).fontSize(14).fontWeight(FontWeight.Medium).width('100%')
            .fontColor(Ui.textPrimaryFor(this.themeRevision))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(app.bundleName).fontSize(11).width('100%')
            .fontColor(Ui.textSecondaryFor(this.themeRevision))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.chosenApp?.bundleName === app.bundleName) {
          Image($r('app.media.ic_check')).width(17).height(17)
            .fillColor(TunBoxColors.primaryFor(this.themeRevision))
        }
      }.width('100%')
    }
    .width('100%').height(48).padding({ left: 10, right: 10 }).borderRadius(10)
    .backgroundColor(this.chosenApp?.bundleName === app.bundleName
      ? TunBoxColors.primaryLightFor(this.themeRevision) : Ui.inputBackground(this.themeRevision))
    .accessibilityText(this.chosenApp?.bundleName === app.bundleName ? app.label + '，已选中' : app.label)
    .onClick(() => { this.chosenApp = app; })
  }

  build() {
    Column({ space: 12 }) {
      Text('添加应用').fontSize(19).fontWeight(FontWeight.Bold).fontColor(Ui.textPrimaryFor(this.themeRevision))
      Row({ space: 4 }) {
        this.InputModeButton('search', '按名称搜索')
        this.InputModeButton('manual', '按包名导入')
      }.width('100%').padding(3).borderRadius(12).backgroundColor(Ui.inputBackground(this.themeRevision))
      if (this.inputMode === 'search') {
        TextInput({ text: this.query, placeholder: '输入应用名、简称或包名' })
          .maxLength(160).fontColor(Ui.textPrimaryFor(this.themeRevision))
          .backgroundColor(Ui.inputBackground(this.themeRevision))
          .onChange((value: string) => { this.updateSearch(value); })
        if (this.suggestions.length > 0) {
          Scroll() {
            Column({ space: 4 }) {
              ForEach(this.suggestions, (app: PresetApp) => {
                this.SuggestionRow(app)
              }, (app: PresetApp): string => app.bundleName)
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: 156 }).scrollBar(BarState.Auto)
          Text('从鸿蒙应用目录匹配。请选中一项后添加。')
            .fontSize(11).fontColor(Ui.textSecondaryFor(this.themeRevision)).width('100%')
        } else {
          Text(this.query.trim().length > 0 ? '目录未找到该应用，可切换到「按包名导入」。'
            : '例如输入「红果」或「B站」查看联想结果。')
            .fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision)).width('100%')
        }
      } else {
        Text('每行一条，支持「名称|包名」，例如 支付宝|com.alipay.mobile.client；也可以只填鸿蒙包名。请勿使用 Android 包名代替鸿蒙包名。')
          .fontSize(12).fontColor(Ui.textSecondaryFor(this.themeRevision))
        TextInput({ text: this.label, placeholder: '名称备注（可选，只用于单条输入）' }).maxLength(40)
          .onChange((v: string) => { this.label = v; }).backgroundColor(Ui.inputBackground(this.themeRevision)).fontColor(Ui.textPrimaryFor(this.themeRevision))
        TextArea({ text: this.packages, placeholder: '支付宝|com.alipay.mobile.client' })
          .height(170).maxLength(65536).fontColor(Ui.textPrimaryFor(this.themeRevision)).backgroundColor(Ui.inputBackground(this.themeRevision))
          .onChange((v: string) => { this.packages = v; })
        // 输入即识别：合法包名全部解析成功时按钮立刻变实心蓝并可点，不合法的行就地标红。
        if (this.packages.trim().length > 0) {
          Text(this.errorText().length > 0 ? this.errorText() : this.previewText())
            .fontSize(11)
            .fontColor(this.errorText().length > 0 ? TunBoxColors.danger : TunBoxColors.textSecondaryFor(this.themeRevision))
            .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        }
      }
      Row({ space: 12 }) {
        Button('取消').layoutWeight(1).backgroundColor(Ui.surfaceStrong(this.themeRevision)).fontColor(Ui.textPrimaryFor(this.themeRevision))
          .onClick(() => this.controller?.close())
        Button('添加到当前名单').layoutWeight(2)
          .backgroundColor(this.canAdd() ? TunBoxColors.primaryFor(this.themeRevision) : Ui.buttonDisabled)
          .fontColor(this.canAdd() ? TunBoxColors.textOnPrimaryFor(this.themeRevision) : TunBoxColors.textSecondaryFor(this.themeRevision))
          .enabled(this.canAdd())
          .onClick(() => this.submit())
      }
    }
    // 沉浸光感适配（官方《组件适配沉浸光感》+《沉浸光感常见问题》）：应用级 enable
    // 后 CustomDialog 默认 ULTRA_THICK 沉浸材质背板；材质层级位于背景色/背景模糊之下，
    // 不透明背景色、背景模糊（COMPONENT_THICK）、backgroundEffect 与自定义 shadow
    // 都会遮挡材质（官方反模式），根容器不再设置，视觉交给系统材质统一接管；
    // 内容层（说明卡/列表行/输入框/按钮）样式保持不动。
    .padding(22).borderRadius(24)
  }
}

/** 预置鸿蒙常用应用（用户 2026-10-14 提供）。2026-10-18 起用户可删除：
 *  删除记录在 AppSettings.appRoutingRemovedPresets，rebuild() 据此跳过。 */
class PresetApp {
  bundleName: string = '';
  label: string = '';
  searchOnly: boolean;
  aliases: string[];
  constructor(bundleName: string, label: string, searchOnly: boolean = false, aliases: string[] = []) {
    this.bundleName = bundleName;
    this.label = label;
    this.searchOnly = searchOnly;
    this.aliases = aliases;
  }
}

const PRESET_APPS: PresetApp[] = [
  new PresetApp('com.tencent.wechat', '微信'),
  new PresetApp('com.ss.hm.ugc.aweme', '抖音'),
  new PresetApp('com.alipay.mobile.client', '支付宝'),
  new PresetApp('com.amap.hmapp', '高德地图'),
  new PresetApp('com.cmbchina.harmony', '招商银行'),
  new PresetApp('com.taobao.taobao4hmos', '淘宝'),
  new PresetApp('com.taobao.idlefish4ohos', '闲鱼'),
  new PresetApp('com.sina.weibo.stage', '微博'),
  new PresetApp('app.huawei.hmos.motor', '鸿蒙智行'),
  new PresetApp('com.sankuai.hmeituan', '美团'),
  new PresetApp('com.jd.hm.mall', '京东'),
  new PresetApp('com.sdu.didi.hmos.psnger', '滴滴出行'),
  // 鱼书开发者的发布条目：https://www.sydxky.cn/detail.php?id=840
  new PresetApp('com.duckeaty.fishreader.huawei', '鱼书', false, ['fishreader', 'yushu']),
  // 鸿蒙包名以华为主题规范的应用列表为准。
  // https://developer.huawei.com/consumer/cn/doc/content/themes-specification-next6-0000002531251229/
  new PresetApp('com.phoenix.read.next', '红果免费短剧', false, ['红果短剧', 'hongguo']),
  new PresetApp('com.xunmeng.pinduoduo.hos', '拼多多', false, ['pdd']),
  new PresetApp('com.baidu.baiduapp', '百度'),
  new PresetApp('com.tencent.mqq', 'QQ'),
  new PresetApp('com.kuaishou.hmapp', '快手'),
  new PresetApp('com.ss.hm.article.news', '今日头条'),
  new PresetApp('com.xingin.xhs_hos', '小红书', false, ['xhs', 'xiaohongshu']),
  new PresetApp('com.tencent.videohm', '腾讯视频'),
  new PresetApp('com.baidu.hmmap', '百度地图'),
  new PresetApp('com.kugou.hmmusic', '酷狗音乐'),
  new PresetApp('com.qiyi.video.hmy', '爱奇艺', false, ['iqiyi']),
  new PresetApp('com.dingtalk.hmos', '钉钉', false, ['dingtalk']),
  new PresetApp('com.bankabc.openharmonyapp.release', '中国农业银行', false, ['农行']),
  new PresetApp('yylx.danmaku.bili', '哔哩哔哩', false, ['B站', 'bilibili']),
  new PresetApp('com.youku.next', '优酷视频'),
  new PresetApp('cn.wps.mobileoffice.hap', 'WPS移动版'),
  new PresetApp('com.ccb.mobilebank.hm', '中国建设银行', false, ['建行']),
  new PresetApp('com.tencent.hm.qqmusic', 'QQ音乐'),
  new PresetApp('com.icbc.harmonyclient', '中国工商银行', false, ['工行']),
  new PresetApp('com.tencent.tmgp.sgame.hw', '王者荣耀'),
  new PresetApp('com.tmri.app.harmony12123', '交管12123'),
  new PresetApp('com.ximalaya.ting.xmharmony', '喜马拉雅'),
  new PresetApp('com.chinarailway.ticketingHM', '铁路12306'),
  new PresetApp('com.ctrip.harmonynext', '携程旅行', false, ['ctrip']),
  new PresetApp('com.larus.nova.hm', '豆包'),
  new PresetApp('com.alibaba.wireless_hmos', '阿里巴巴', false, ['1688']),
  new PresetApp('com.quark.ohosbrowser', '夸克', false, ['夸克浏览器']),
  new PresetApp('com.sankuai.dianping', '大众点评'),
  new PresetApp('com.qunar.hos', '去哪儿旅行'),
  new PresetApp('com.baidu.netdisk.hmos', '百度网盘'),
  new PresetApp('com.boc.bocsoft.mbs.personal', '中国银行', false, ['中行']),
  new PresetApp('com.lemon.hm.lv', '剪映'),
  new PresetApp('com.tencent.qqmail.hmos', 'QQ邮箱'),
  new PresetApp('com.tencent.meeting.app', '腾讯会议'),
  // 按鸿蒙应用下载榜选取常用应用，保留原生包名。
  // https://fangzhou.club/rankings/app-download
  new PresetApp('com.droi.tong', '卓易通'),
  new PresetApp('com.huawei.pillSteward', '药管家'),
  new PresetApp('com.chinamobile.cmcc', '中国移动', false, ['移动', '10086']),
  new PresetApp('com.unionpay.hmos.wallet', '云闪付', false, ['银联', 'unionpay']),
  new PresetApp('com.tongcheng.hmos', '同程旅行'),
  new PresetApp('cn.gov.tax.its.hm', '个人所得税', false, ['个税']),
  new PresetApp('com.luna.hm.music', '汽水音乐'),
  new PresetApp('com.aliyun.tongyi4ohos', '千问', false, ['通义千问', '通义', 'Qwen']),
  new PresetApp('com.wuba.life', '58同城'),
  new PresetApp('com.tencent.wework.hmos', '企业微信', false, ['企微', 'WeCom']),
  new PresetApp('com.psbc.mbank.hm', '邮储银行', false, ['中国邮政储蓄银行', '邮政银行']),
  new PresetApp('com.ct.client.hm', '中国电信', false, ['电信', '10000']),
  new PresetApp('com.intsig.camscanner.hap', '扫描全能王'),
  new PresetApp('com.meitu.meitupic', '美图秀秀'),
  new PresetApp('com.sinovatech.unicom.ha', '中国联通', false, ['联通', '10010']),
  new PresetApp('com.easy.hmos.abroad', '出境易'),
  new PresetApp('com.zuoyebang.homework', '作业帮'),
  new PresetApp('com.wsgw.harmonyAPP', '网上国网'),
  new PresetApp('com.zhihu.hmos', '知乎', false, ['zhihu']),
  new PresetApp('com.hicorenational.antifraud.hmy', '国家反诈中心'),
  new PresetApp('com.xunlei.thunder', '迅雷'),
  new PresetApp('com.ss.dcar.auto', '懂车帝'),
  new PresetApp('me.ele.eleme', '淘宝闪购', false, ['饿了么', 'eleme']),
  new PresetApp('com.pingan.oharm.carowner', '平安好车主'),
  new PresetApp('com.xs.fm.next', '番茄畅听'),
  new PresetApp('com.fliggy.hmos', '飞猪旅行', false, ['飞猪', 'Fliggy']),
  new PresetApp('com.umetrip.hm.app', '航旅纵横'),
  new PresetApp('com.tianyancha.skyeye.hm', '天眼查'),
  new PresetApp('com.tencent.hm.news', '腾讯新闻'),
  new PresetApp('com.yumc.kfc.superapp', '肯德基'),
  new PresetApp('cn.damai.hongmeng', '大麦'),
  new PresetApp('com.ss.hm.article.video', '西瓜视频'),
  new PresetApp('com.jd.jrapp.hongmeng', '京东金融'),
  new PresetApp('com.app.xt.retouch', '醒图'),
  new PresetApp('com.wudaokou.hippo_hmos', '盒马', false, ['盒马鲜生']),
  new PresetApp('com.meituan.takeaway', '美团外卖'),
  new PresetApp('com.cainiao.cainiao4hmos', '菜鸟', false, ['菜鸟裹裹']),
  new PresetApp('com.zhuanzhuan.hmoszz', '转转'),
  new PresetApp('com.bankcomm.mobshos', '交通银行', false, ['交行']),
  new PresetApp('com.cctv.yangshipin.app.harmonyp', '央视频'),
  new PresetApp('cn.hsa.app.hos', '国家医保服务平台', false, ['国家医保', '医保']),
  new PresetApp('com.tmall.tmall4hmos', '天猫'),
  new PresetApp('com.netease.cloudmusic.hm', '网易云音乐', false, ['网易云', '云音乐', 'NetEase Cloud Music']),
  new PresetApp('com.moji.hmweather', '墨迹天气'),
  new PresetApp('com.sfexpress.mainlandapp', '顺丰速运', false, ['顺丰', 'SF Express']),
  new PresetApp('com.hexin.hmn.sjcg', '同花顺', false, ['10jqka', 'tonghuashun']),
  new PresetApp('com.xueqiu.hm', '雪球', false, ['xueqiu']),
  new PresetApp('com.eastmoney.hmn.berlin', '东方财富', false, ['东财', 'eastmoney']),
  new PresetApp('com.ss.feishu', '飞书', false, ['feishu']),
  new PresetApp('com.tencent.docsohos', '腾讯文档'),
  new PresetApp('com.hellobike.app', '哈啰', false, ['哈啰出行', 'hellobike']),
  new PresetApp('com.lalamove.huolala.clienthar', '货拉拉', false, ['lalamove']),
  new PresetApp('com.starbuckschina.mystarbucksmoments', '星巴克', false, ['Starbucks']),
  new PresetApp('com.dewu.hos', '得物', true),
  new PresetApp('com.happyelements.OhosAnimal', '开心消消乐', true),
  new PresetApp('com.tencent.tmgp.pubgmhd.hw', '和平精英', true),
  new PresetApp('com.tencent.jkchess.huawei', '金铲铲之战', true),
  new PresetApp('com.kiloo.subwaysurf.huaweihm', '地铁跑酷', true),
  new PresetApp('com.huawei.hmos.browser', '华为浏览器', true),
  new PresetApp('com.huawei.hmos.ailife', '智慧生活', true),
  new PresetApp('com.huawei.hmos.health', '华为运动健康', true, ['运动健康']),
  new PresetApp('com.huawei.hmos.meetime', '畅连', true),
  new PresetApp('com.huawei.hmsapp.himovie', '华为视频', true),
  new PresetApp('com.huawei.hmsapp.music', '华为音乐', true),
  new PresetApp('com.huawei.hmsapp.books', '华为阅读', true),
  new PresetApp('com.huawei.hmsapp.appgallery', '华为应用市场', true, ['应用市场']),
];

function normalizeAppSearch(text: string): string {
  return text.toLowerCase().replace(/\s+/g, '');
}

function appSearchRank(label: string, bundleName: string, aliases: string[], keyword: string): number {
  let rank = 0;
  for (const value of [label, bundleName, ...aliases]) {
    const normalized = normalizeAppSearch(value);
    if (normalized === keyword) { return 3; }
    if (normalized.startsWith(keyword)) { rank = Math.max(rank, 2); }
    else if (normalized.includes(keyword)) { rank = Math.max(rank, 1); }
  }
  return rank;
}

function findCatalogApps(query: string): PresetApp[] {
  const keyword = normalizeAppSearch(query);
  if (keyword.length === 0) { return []; }
  return PRESET_APPS
    .filter((app: PresetApp): boolean => appSearchRank(app.label, app.bundleName, app.aliases, keyword) > 0)
    .sort((a: PresetApp, b: PresetApp): number =>
      appSearchRank(b.label, b.bundleName, b.aliases, keyword) - appSearchRank(a.label, a.bundleName, a.aliases, keyword)
      || a.label.localeCompare(b.label))
    .slice(0, 8);
}

/** 应用接管范围：先编辑草稿，统一保存；不将目录伪装为已安装列表。 */
@Entry
@Component
struct AppRoutingPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State mode: string = 'all';
  @State included: string[] = [];
  @State excluded: string[] = [];
  @State customApps: AppRoutingCustomApp[] = [];
  /** 用户已删除的预置包名（持久化；rebuild 据此隐藏预置行） */
  @State removedPresets: string[] = [];
  @State needsReview: boolean = false;
  @State query: string = '';
  @State selectedOnly: boolean = false;
  @State private changedOnly: boolean = false;
  @State rows: RoutingRow[] = [];
  @State busy: boolean = true;
  @State ready: boolean = false;
  @State dirty: boolean = false;
  @State resultText: string = '';
  @State private savedRouting: AppRoutingRuntime | null = null;
  @State private liveRouting: AppRoutingRuntime | null = null;
  @State private vpnConnected: boolean = false;
  @State private checkingVpn: boolean = true;
  @State private vpnTransition: boolean = false;
  @State private applying: boolean = false;
  private liveRevision: number = 0;
  private connectionSubscription: number = -1;
  /** 批量删除：先勾选草稿，统一确认后移除；保存前不改当前 VPN。 */
  @State batchMode: boolean = false;
  @State pendingDeletes: string[] = [];
  private original: string = '';
  private orchestrator: ConnectionOrchestrator = ConnectionOrchestrator.instance();
  private saveDialog?: CustomDialogController;
  private inputDialog: CustomDialogController = new CustomDialogController({
    builder: RoutingInputDialog({ onAdd: (text: string, label: string): boolean => this.addPackages(text, label) }),
    autoCancel: false
  });

  aboutToAppear(): void { this.load(); }

  onPageShow(): void {
    if (this.connectionSubscription < 0) {
      this.connectionSubscription = ConnectionEvents.subscribe((event: ConnEvent): void => {
        if (event.kind === ConnEventKind.STATE || event.kind === ConnEventKind.EXIT) { this.refreshLive(); }
      });
    }
    this.refreshLive();
  }

  onPageHide(): void {
    this.liveRevision++;
    if (this.connectionSubscription >= 0) {
      ConnectionEvents.unsubscribe(this.connectionSubscription);
      this.connectionSubscription = -1;
    }
  }

  aboutToDisappear(): void {
    this.onPageHide();
    this.saveDialog?.close();
  }

  private async refreshLive(): Promise<void> {
    if (!this.ready) { return; }
    const revision = ++this.liveRevision;
    this.vpnTransition = isBusyState(this.orchestrator.state) || this.orchestrator.isRestarting();
    const authority = await this.orchestrator.authorityState();
    if (revision !== this.liveRevision) { return; }
    this.vpnConnected = authority.connected;
    this.vpnTransition = isBusyState(this.orchestrator.state) || this.orchestrator.isRestarting();
    this.checkingVpn = false;
    this.liveRouting = null;
    if (authority.connected && authority.appRoutingMode.length > 0) {
      try {
        this.liveRouting = AppRoutingPolicy.fromTransport(authority.appRoutingMode, authority.appRoutingPackagesJson, false);
        if (this.savedRoutingApplied()) { this.resultText = ''; }
      } catch (_error) { /* 旧会话或无效快照留作待确认。 */ }
    }
    if (this.changedOnly) { this.rebuild(); }
  }

  private refreshSavedRouting(): void {
    try {
      this.savedRouting = AppRoutingPolicy.runtime(this.mode, this.included, this.excluded, this.needsReview);
    } catch (_error) { this.savedRouting = null; }
  }

  private savedRoutingApplied(): boolean {
    const saved = this.savedRouting;
    const live = this.liveRouting;
    return this.vpnConnected && saved !== null && live !== null && AppRoutingPolicy.sameRuntime(saved, live);
  }

  private vpnRoutingStatus(): string {
    if (this.applying) { return '正在应用已保存的分流…'; }
    if (this.checkingVpn || this.vpnTransition) { return '正在确认 VPN 分流状态…'; }
    if (this.savedRouting === null) { return '请先确认并保存分流设置'; }
    if (!this.vpnConnected) { return '已保存 · 下次连接生效'; }
    const live = this.liveRouting;
    if (live === null) { return '已保存 · 当前连接的分流待确认'; }
    const count = live.packages.length;
    const current = live.mode === 'include' ? count + ' 个应用进 VPN'
      : live.mode === 'exclude' && count > 0 ? count + ' 个应用绕过 VPN' : '全部应用进 VPN';
    return (this.savedRoutingApplied() ? '已生效' : '已保存 · 待生效') + ' · 当前 VPN：' + current;
  }

  private async applySaved(connectIfOffline: boolean): Promise<void> {
    this.applying = true;
    this.resultText = '';
    try {
      const applied = await this.orchestrator.applySavedAppRouting(connectIfOffline);
      if (!applied && (connectIfOffline || this.vpnConnected)) {
        this.resultText = '配置已保存，本次未能应用，可重试。';
      }
    } catch (e) {
      this.resultText = '配置已保存，连接失败。可重试，或返回首页查看原因。';
    } finally {
      this.applying = false;
      await this.refreshLive();
    }
  }

  private async retryApply(): Promise<void> {
    if (this.busy || this.dirty || this.savedRouting === null || this.vpnTransition || this.savedRoutingApplied()) {
      return;
    }
    this.busy = true;
    try { await this.applySaved(true); }
    finally { this.busy = false; }
  }

  private async load(): Promise<void> {
    this.busy = true;
    this.resultText = '';
    try {
      const context = getContext(this) as Context;
      this.orchestrator.init(context);
      await SettingsService.init(context);
      const settings = await SettingsService.load();
      this.mode = settings.appRoutingMode;
      this.included = settings.includedApps.slice();
      this.excluded = settings.excludedApps.slice();
      this.customApps = settings.appRoutingCustomApps.slice();
      this.removedPresets = settings.appRoutingRemovedPresets.slice();
      this.needsReview = settings.appRoutingNeedsReview;
      this.openSelectedView();
      this.original = this.fingerprint();
      this.refreshSavedRouting();
      this.ready = true;
      this.rebuild();
      await this.refreshLive();
    } catch (e) {
      this.resultText = '读取应用分流失败';
    } finally { this.busy = false; }
  }

  private fingerprint(): string {
    return JSON.stringify([this.mode, this.included, this.excluded,
      this.customApps, this.removedPresets, this.needsReview]);
  }

  private current(): string[] { return this.mode === 'include' ? this.included : this.excluded; }

  private setCurrent(packages: string[]): void {
    if (this.mode === 'include') { this.included = packages; } else { this.excluded = packages; }
    this.rebuild();
  }

  private addRow(rows: RoutingRow[], name: string, label: string, source: string, searchOnly: boolean = false,
    aliases: string[] = []): void {
    if (rows.some((r: RoutingRow) => r.bundleName === name)) { return; }
    const row = new RoutingRow();
    row.bundleName = name;
    row.label = label.length > 0 ? label : name;
    row.source = source;
    row.searchOnly = searchOnly;
    row.aliases = aliases;
    row.selected = this.mode !== 'all' && this.current().includes(name);
    rows.push(row);
  }

  private rebuild(): void {
    const rows: RoutingRow[] = [];
    const baseline = this.changeBaseline();
    const savedPackages = this.included.concat(this.excluded,
      this.changedOnly && baseline !== null ? baseline.packages : []);
    // 预置鸿蒙常用应用包名（用户 2026-10-14 提供）：默认全部不勾选，
    // 用户按需勾选（selected 仅在已存名单中才置位，见 addRow）。
    // 2026-10-18 用户要求：**自带包名也必须能删** —— 这里跳过用户已删除的那些
    // （removedPresets 已持久化），否则删掉后 rebuild() 又把它们加回来。
    for (const preset of PRESET_APPS) {
      if (this.removedPresets.includes(preset.bundleName)) { continue; }
      const searchOnly = preset.searchOnly && !savedPackages.includes(preset.bundleName)
        && !this.customApps.some((app: AppRoutingCustomApp): boolean => app.bundleName === preset.bundleName);
      this.addRow(rows, preset.bundleName, preset.label,
        preset.searchOnly ? '鸿蒙应用目录' : '预置 · 常用应用', searchOnly, preset.aliases);
    }
    for (const app of this.customApps) { this.addRow(rows, app.bundleName, app.label, '手动添加'); }
    for (const name of savedPackages) { this.addRow(rows, name, '', '已有名单'); }
    const keyword = normalizeAppSearch(this.query);
    for (const row of rows) {
      row.searchRank = keyword.length > 0 ? appSearchRank(row.label, row.bundleName, row.aliases, keyword)
        : row.searchOnly && !this.changedOnly ? 0 : 1;
    }
    this.rows = rows.filter((r: RoutingRow): boolean => r.searchRank > 0 && (this.changedOnly
      ? !this.needsReview && baseline !== null
        && this.routeLabel(baseline.mode, baseline.packages.includes(r.bundleName)) !== this.routeLabel(this.mode, r.selected)
      : !this.selectedOnly || r.selected))
      .sort((a: RoutingRow, b: RoutingRow) => b.searchRank - a.searchRank || a.label.localeCompare(b.label));
    // 批量删除的勾选只保留仍存在的条目（搜索过滤不清空勾选，删除后不留幽灵计数）
    this.pendingDeletes = this.pendingDeletes.filter((name: string) => rows.some((r: RoutingRow) => r.bundleName === name));
    this.dirty = this.fingerprint() !== this.original;
  }

  private selectMode(mode: string): void {
    if (!this.ready || this.busy || this.batchMode) { return; }
    this.mode = mode;
    this.needsReview = false;
    this.openSelectedView();
    this.resultText = '';
    this.rebuild();
  }

  private toggle(name: string): void {
    if (!this.ready || this.mode === 'all' || this.busy) { return; }
    const current = this.current();
    const next = current.includes(name) ? current.filter((p: string) => p !== name) : current.concat([name]);
    if (next.length > 256 && next.length > current.length) { this.toast('每份名单最多 256 个应用'); return; }
    this.setCurrent(next);
  }

  private openSelectedView(): void {
    this.selectedOnly = this.mode !== 'all' && this.current().length > 0 && this.query.trim().length === 0;
  }

  private onRowTap(bundleName: string): void {
    if (!this.ready || this.busy) { return; }
    if (this.batchMode) {
      this.toggleDelete(bundleName);
    } else if (this.mode === 'all') {
      this.toast('先选择「所选直连」或「所选进 VPN」，再勾选应用');
    } else {
      this.toggle(bundleName);
    }
  }

  private selectVisible(select: boolean): void {
    const names = this.rows.map((r: RoutingRow) => r.bundleName);
    const next = select ? AppRoutingPolicy.normalizePackages(this.current().concat(names))
      : this.current().filter((name: string) => !names.includes(name));
    if (next.length > 256 && next.length > this.current().length) { this.toast('当前结果超出 256 个上限，请缩小搜索范围'); return; }
    this.setCurrent(next);
  }

  private addPackages(text: string, label: string): boolean {
    // 每行支持「名称|包名」「包名|名称」与纯包名；名称逐条进手动目录用于显示。
    const entries = AppRoutingPolicy.parseEntries(text, label);
    const error = AppRoutingPolicy.entriesError(entries);
    if (error.length > 0) { this.toast(error); return false; }
    const packages = AppRoutingPolicy.normalizePackages(entries.map((entry: AppRoutingEntry) => entry.bundleName));
    const next = AppRoutingPolicy.normalizePackages(this.current().concat(packages));
    const validationError = AppRoutingPolicy.validationError(this.mode,
      this.mode === 'include' ? next : this.included,
      this.mode === 'exclude' ? next : this.excluded, this.needsReview);
    if (validationError.length > 0) { this.toast(validationError); return false; }
    const apps = this.customApps.slice();
    for (const entry of entries) {
      const name = entry.bundleName.trim();
      if (!apps.some((app: AppRoutingCustomApp) => app.bundleName === name)) {
        const app = new AppRoutingCustomApp();
        app.bundleName = name;
        app.label = entry.label.trim();
        apps.push(app);
      }
    }
    if (apps.length > 512) { this.toast('手动目录最多 512 项，请先整理已有条目'); return false; }
    this.customApps = apps;
    this.setCurrent(next);
    this.toast(`已添加到草稿：${packages.length} 项，保存后生效`);
    return true;
  }

  /** 进入/退出批量删除：进入时清空上一轮勾选，退出不改变草稿。 */
  private toggleBatchMode(): void {
    if (this.busy) { return; }
    this.batchMode = !this.batchMode;
    if (this.changedOnly) { this.changedOnly = false; this.rebuild(); }
    this.pendingDeletes = [];
  }

  private toggleDelete(name: string): void {
    if (this.busy) { return; }
    this.pendingDeletes = this.pendingDeletes.includes(name)
      ? this.pendingDeletes.filter((p: string) => p !== name)
      : this.pendingDeletes.concat([name]);
  }

  private selectVisibleForDelete(select: boolean): void {
    this.pendingDeletes = select ? this.rows.map((r: RoutingRow) => r.bundleName) : [];
  }

  /** 批量删除：一份确认，一次清掉两份名单 + 手动目录，预置条目同时记入已删除名单。 */
  private async deleteSelected(): Promise<void> {
    if (this.busy || !this.ready) { return; }
    const names = this.pendingDeletes.slice();
    if (names.length === 0) { this.toast('请先勾选要删除的应用'); return; }
    const presetCount = names.filter((name: string) => PRESET_APPS.some((p: PresetApp) => p.bundleName === name)).length;
    try {
      const response = await promptAction.showDialog({ title: '批量删除应用条目',
        message: `将移除 ${names.length} 项（两份名单及手动目录）`
          + `${presetCount > 0 ? `，其中 ${presetCount} 个预置条目保存后不再出现` : ''}。保存前不会改变当前 VPN。`,
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') }, { text: '删除', color: $r('app.color.ui_text_error') }] });
      if (response.index !== 1) { return; }
      this.included = this.included.filter((p: string) => !names.includes(p));
      this.excluded = this.excluded.filter((p: string) => !names.includes(p));
      this.customApps = this.customApps.filter((app: AppRoutingCustomApp) => !names.includes(app.bundleName));
      const removed = this.removedPresets.slice();
      for (const name of names) {
        if (PRESET_APPS.some((p: PresetApp) => p.bundleName === name) && !removed.includes(name)) {
          removed.push(name);
        }
      }
      this.removedPresets = removed;
      this.pendingDeletes = [];
      this.batchMode = false;
      this.rebuild();
      this.toast(`已移除 ${names.length} 项，点「保存」后生效`);
    } catch (e) { /* 取消不改变草稿。 */ }
  }

  private async removeEntry(name: string): Promise<void> {
    if (this.busy || !this.ready) { return; }
    const isPreset = PRESET_APPS.some((p: PresetApp) => p.bundleName === name);
    try {
      const response = await promptAction.showDialog({ title: '移除应用条目',
        message: `${name}\n从两份名单及手动目录移除`
          + `${isPreset ? '，并从预置常用应用里删除（保存后不会再出现）' : ''}。保存前不会改变当前 VPN。`,
        buttons: [{ text: '取消', color: $r('app.color.ui_text_secondary') }, { text: '移除', color: $r('app.color.ui_text_blue') }] });
      if (response.index !== 1) { return; }
      this.included = this.included.filter((p: string) => p !== name);
      this.excluded = this.excluded.filter((p: string) => p !== name);
      this.customApps = this.customApps.filter((app: AppRoutingCustomApp) => app.bundleName !== name);
      // 预置项：记入"已删除"名单，否则 rebuild() 会立刻把它加回来（删不掉的真因）
      if (isPreset && !this.removedPresets.includes(name)) {
        this.removedPresets = this.removedPresets.concat([name]);
      }
      this.rebuild();
      if (isPreset) { this.toast('已移除预置条目，点「保存」后永久生效'); }
    } catch (e) { /* 取消不改变草稿。 */ }
  }

  private async exportList(): Promise<void> {
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.current().join('\n')));
      this.toast('当前名单已复制，每行一个包名');
    } catch (e) { this.toast('复制失败，请重试'); }
  }

  private saveSummary(): string {
    if (this.mode === 'include') { return `${this.included.length} 个应用进 VPN，其余直接联网。`; }
    if (this.mode === 'exclude' && this.excluded.length > 0) {
      return `${this.excluded.length} 个应用直接联网，其余进 VPN。`;
    }
    return '全部应用进 VPN。';
  }

  private openSaveDialog(): void {
    if (this.busy || !this.ready || !this.dirty) { return; }
    const error = AppRoutingPolicy.validationError(this.mode, this.included, this.excluded, this.needsReview);
    if (error.length > 0) { this.toast(error); return; }
    this.saveDialog = new CustomDialogController({
      builder: RoutingSaveDialog({
        summary: this.saveSummary(),
        onConfirm: (applyNow: boolean): void => { this.save(applyNow); }
      }),
      alignment: DialogAlignment.Bottom,
      offset: { dx: 0, dy: -16 },
      width: '92%',
      customStyle: true,
      autoCancel: true
    });
    this.saveDialog.open();
  }

  private async save(applyNow: boolean): Promise<void> {
    if (this.busy || !this.ready || !this.dirty) { return; }
    this.busy = true;
    try {
      // 字段级写入（patchSettings）：只覆盖本页字段。旧写法 load()→改→save(整份) 会把
      // 同一窗口内别的写者（设置页节点选择、订阅刷新）整份盖掉。
      await SettingsService.patchSettings((current: AppSettings): void => {
        current.appRoutingMode = this.mode;
        current.appRoutingNeedsReview = false;
        current.includedApps = this.included.slice();
        current.excludedApps = this.excluded.slice();
        current.appRoutingCustomApps = this.customApps.slice();
        current.appRoutingRemovedPresets = this.removedPresets.slice();
      });
      await SettingsService.flushNow();
      this.needsReview = false;
      this.query = '';
      this.openSelectedView();
      this.original = this.fingerprint();
      this.refreshSavedRouting();
      this.rebuild();
      this.resultText = '';
      await this.refreshLive();
      if (applyNow && !this.savedRoutingApplied()) { await this.applySaved(false); }
      this.toast('分流设置已保存');
    } catch (e) { this.toast('保存未完成，请重试'); }
    finally { this.busy = false; }
  }

  private toast(message: string): void { promptAction.showToast({ message: message }); }

  private async back(): Promise<void> {
    if (this.busy) { return; }
    if (!this.dirty) { router.back(); return; }
    try {
      const response = await promptAction.showDialog({ title: '尚未保存', message: '离开会丢弃本页草稿，不会改变已保存的应用分流。',
        buttons: [{ text: '继续编辑', color: $r('app.color.ui_text_blue') }, { text: '放弃并离开', color: $r('app.color.ui_text_secondary') }] });
      if (response.index === 1) { router.back(); }
    } catch (e) { /* 系统取消对话框时留在编辑页。 */ }
  }

  onBackPress(): boolean { this.back(); return true; }

  /** 应用图标底色：按 bundleName 稳定哈希从文档 §1.1 色板的浅色底里固定取一。
   * 三个浅色底均为设计令牌（深色模式有对应派生值），取色确定、与勾选态无关。 */
  private iconBg(name: string): ResourceColor {
    let hash: number = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) % 9973;
    }
    const palette: ResourceColor[] = [
      TunBoxColors.primaryLightFor(this.themeRevision),
      TunBoxColors.successLight,
      TunBoxColors.dangerLight
    ];
    return palette[hash % palette.length];
  }

  @Builder
  ModeChip(mode: string, label: string) {
    Button(label)
      .height(44).layoutWeight(1).padding({ left: 2, right: 2 })
      .fontSize(13).fontWeight(this.mode === mode ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.mode === mode ? TunBoxColors.primaryFor(this.themeRevision) : TunBoxColors.textSecondaryFor(this.themeRevision))
      .backgroundColor(this.mode === mode ? TunBoxColors.surfaceCard(this.themeRevision) : Color.Transparent)
      .borderRadius(10)
      .enabled(this.ready && !this.busy && !this.batchMode)
      .accessibilityText(this.mode === mode ? label + '，已选中' : label)
      .onClick(() => this.selectMode(mode))
  }

  @Builder
  SelectionViewButton(onlySelected: boolean) {
    Button(onlySelected ? `已选（${this.current().length}）` : '全部应用')
      .fontSize(12).height(36).padding({ left: 10, right: 10 })
      .fontWeight(!this.changedOnly && this.selectedOnly === onlySelected ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(!this.changedOnly && this.selectedOnly === onlySelected
        ? TunBoxColors.primaryFor(this.themeRevision) : TunBoxColors.textSecondaryFor(this.themeRevision))
      .backgroundColor(!this.changedOnly && this.selectedOnly === onlySelected
        ? TunBoxColors.primaryLightFor(this.themeRevision) : Color.Transparent)
      .enabled(!this.busy)
      .onClick(() => {
        this.changedOnly = false;
        this.selectedOnly = onlySelected;
        if (onlySelected) { this.query = ''; }
        this.rebuild();
      })
  }

  private routeLabel(mode: string, selected: boolean): string {
    return (mode === 'include' && !selected) || (mode === 'exclude' && selected) ? '绕过 VPN' : '进 VPN';
  }

  private confirmedVpnRoute(bundle: string): string {
    const live = this.liveRouting;
    if (!this.vpnConnected || this.vpnTransition || live === null) { return ''; }
    return this.routeLabel(live.mode, live.packages.includes(bundle)) === '绕过 VPN' ? 'bypass' : 'tunnel';
  }

  private changeBaseline(): AppRoutingRuntime | null {
    return this.vpnConnected && !this.vpnTransition && this.liveRouting !== null ? this.liveRouting : this.savedRouting;
  }

  private rowRoutingText(row: RoutingRow): string {
    if (this.needsReview) { return '分流待确认'; }
    const draft = this.routeLabel(this.mode, row.selected);
    if (this.changedOnly) {
      const baseline = this.changeBaseline();
      if (baseline !== null) {
        return this.routeLabel(baseline.mode, baseline.packages.includes(row.bundleName)) + ' → ' + draft;
      }
    }
    const live = this.liveRouting;
    if (!this.vpnTransition && live !== null && this.vpnConnected) {
      const applied = this.routeLabel(live.mode, live.packages.includes(row.bundleName));
      if (applied === draft) { return applied; }
      return '当前' + applied + ' · ' + (this.dirty ? '草稿' : '待生效') + draft;
    }
    return (this.dirty ? '草稿 · ' : '设置 · ') + draft;
  }

  @Builder
  AppRow(row: RoutingRow) {
    Row({ space: 6 }) {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 10 }) {
          Text(row.label.substring(0, 1))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(TunBoxColors.primaryFor(this.themeRevision))
            .width(36).height(36).textAlign(TextAlign.Center).borderRadius(9)
            .backgroundColor(this.iconBg(row.bundleName))
          Column({ space: 3 }) {
            Text(row.label).fontSize(14).fontWeight(FontWeight.Bold)
              .fontColor(TunBoxColors.textPrimaryFor(this.themeRevision))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
            Text(row.bundleName).fontSize(11).fontColor(TunBoxColors.textMutedFor(this.themeRevision))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
            Text(this.rowRoutingText(row)).fontSize(11).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          if (this.batchMode || this.mode !== 'all') {
            Stack({ alignContent: Alignment.Center }) {
              if (this.batchMode ? this.pendingDeletes.includes(row.bundleName) : row.selected) {
                Image($r('app.media.ic_check')).width(14).height(14)
                  .fillColor(this.batchMode ? TunBoxColors.danger : TunBoxColors.primaryFor(this.themeRevision))
              }
            }
            .width(22).height(22).borderRadius(6)
            .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
            .backgroundColor((this.batchMode ? this.pendingDeletes.includes(row.bundleName) : row.selected)
              ? TunBoxColors.primaryLightFor(this.themeRevision) : Color.Transparent)
          }
        }.width('100%')
      }
      .layoutWeight(1).constraintSize({ minHeight: 70 }).padding({ left: 10, right: 4, top: 5, bottom: 5 })
      .backgroundColor(Color.Transparent)
      .enabled(!this.busy)
      .accessibilityText(row.label)
      .accessibilityDescription(this.batchMode ? (this.pendingDeletes.includes(row.bundleName) ? '已勾选' : '未勾选')
        : this.rowRoutingText(row) + '，' + row.source)
      .onClick(() => this.onRowTap(row.bundleName))

      if (!this.batchMode) {
        Button('日志').fontSize(11).height(40).padding({ left: 8, right: 8 })
          .backgroundColor(Color.Transparent).fontColor(TunBoxColors.primaryFor(this.themeRevision))
          .accessibilityText('开始 ' + row.label + ' 的 15 秒日志采集').enabled(!this.busy)
          .onClick((): void => {
            this.getUIContext().getRouter().pushUrl({
              url: 'pages/RouteLogsPage',
              params: { appBundle: row.bundleName, appLabel: row.label,
                appVpnRoute: this.confirmedVpnRoute(row.bundleName), startAppSample: 'yes' }
            }).catch((): void => { this.toast('无法打开实时日志'); });
          })
        Button('移除').fontSize(11).height(40).padding({ left: 8, right: 8 })
          .backgroundColor(Color.Transparent).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
          .accessibilityText('移除 ' + row.label).enabled(!this.busy)
          .onClick(() => this.removeEntry(row.bundleName))
      }
    }
    .width('100%').padding({ right: 5 }).borderRadius(14)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
    .border({
      width: 1,
      color: this.batchMode && this.pendingDeletes.includes(row.bundleName) ? TunBoxColors.danger
        : row.selected ? TunBoxColors.primaryFor(this.themeRevision) : TunBoxColors.cardBorder(this.themeRevision)
    })
  }

  /** 路由推入式子页统一转场：水平滑动 + 淡入淡出（与页签切换同规格，见 TunBoxMotion） */
  pageTransition() {
    PageTransitionEnter({ duration: TunBoxMotion.ms, curve: TunBoxMotion.curve })
      .translate({ x: TunBoxMotion.slidePercent, y: 0 }).opacity(0)
    PageTransitionExit({ duration: TunBoxMotion.ms, curve: TunBoxMotion.curve })
      .translate({ x: `-${TunBoxMotion.slidePercent}`, y: 0 }).opacity(0)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 底层背景列（文档 §1：系统全局底色，深浅色经 TunBoxColors 解析；不再用渐变/玻璃底）
      Column().width('100%').height('100%').linearGradient({ angle: 180, colors: [[TunBoxColors.bgGradientStart(this.themeRevision), 0.0], [TunBoxColors.bgGradientEnd(this.themeRevision), 1.0]] })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      Column() {
        // 顶部导航（文档 §2.1）：返回接既有 back()（含未保存草稿确认），rightSlot 承载既有「保存」按钮
        TopNavBar({ title: '应用分流', hasBack: true, onBack: (): void => { this.back(); } }) {
          Row({ space: 8 }) {
            Button(this.busy ? '请稍候…' : this.dirty ? '保存更改' : '保存').fontSize(14)
              .backgroundColor(TunBoxColors.primaryFor(this.themeRevision)).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
              .borderRadius(TunBoxGeometry.controlRadius)
              .enabled(this.ready && !this.busy && this.dirty)
              .onClick(() => { this.openSaveDialog(); })
          }
        }
        if (!this.ready) {
          Column({ space: 10 }) {
            if (this.busy) {
              LoadingProgress().width(24).height(24).color(TunBoxColors.primaryFor(this.themeRevision))
              Text('正在读取应用分流…').fontSize(14).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
            } else {
              Text(this.resultText).fontSize(14).fontColor(TunBoxColors.textPrimaryFor(this.themeRevision))
              Button('重试').onClick(() => { this.load(); })
            }
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          Column({ space: 10 }) {
            Row({ space: 4 }) {
              this.ModeChip('all', '全部进 VPN')
              this.ModeChip('exclude', '所选直连')
              this.ModeChip('include', '所选进 VPN')
            }.width('100%').padding(4).borderRadius(12).backgroundColor(TunBoxColors.controlTrackSoft(this.themeRevision))
            Row({ space: 8 }) {
              Text(this.vpnRoutingStatus()).layoutWeight(1).fontSize(12)
                .fontColor(TunBoxColors.textPrimaryFor(this.themeRevision))
              if (this.savedRouting !== null && !this.savedRoutingApplied() && !this.batchMode) {
                Button(this.vpnConnected || this.resultText.length > 0 ? '重试应用' : '连接并应用').fontSize(12).height(36)
                  .enabled(!this.busy && !this.dirty && !this.checkingVpn && !this.vpnTransition)
                  .onClick((): void => { this.retryApply(); })
              }
            }.width('100%')
            Text('绕过 VPN 的流量不会出现在实时日志中。').width('100%').fontSize(12)
              .fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
            Column({ space: 7 }) {
              Text(this.needsReview ? '旧名单存在冲突，请先明确选择一种模式'
                : this.mode === 'all' ? '所有应用进入 VPN'
                : this.mode === 'exclude' && this.excluded.length === 0 ? '未选直连应用，全部应用进 VPN'
                : `已选 ${this.current().length} 个应用`)
                .fontSize(16).fontWeight(FontWeight.Bold).fontColor(TunBoxColors.textPrimaryFor(this.themeRevision)).width('100%')
              Text(this.mode === 'all' ? '要分别设置，先选择「所选直连」或「所选进 VPN」。'
                : this.mode === 'include' ? '勾选的应用进 VPN，其余直接联网。' : '勾选的应用直接联网，其余进 VPN。')
                .fontSize(12).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision)).width('100%')
              if (this.mode === 'include' && this.included.length === 0) {
                Text('请点击下方应用，至少勾选一项再保存。')
                  .fontSize(11).fontColor(TunBoxColors.primaryFor(this.themeRevision)).width('100%')
              }
            }.width('100%').padding(16).borderRadius(TunBoxGeometry.cardRadiusSmall)
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
              .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
            Text('搜索鸿蒙应用目录。找不到应用时可按包名添加。')
              .fontSize(11).fontColor(TunBoxColors.textMutedFor(this.themeRevision)).width('100%')
            // 搜索框（文档 §3.3：高 42 / surfaceCard 底 / 圆角 14 / 描边 cardBorder / 前置 ic_search 16 textMuted；
            // 搜索过滤逻辑不变）
            Row({ space: 8 }) {
              Image($r('app.media.ic_search')).width(16).height(16).fillColor(TunBoxColors.textMutedFor(this.themeRevision))
              TextInput({ text: this.query, placeholder: '搜索应用名、简称或包名' })
                .fontSize(14).fontColor(TunBoxColors.textPrimaryFor(this.themeRevision)).placeholderColor(TunBoxColors.textMutedFor(this.themeRevision))
                .backgroundColor(Color.Transparent).padding(0).height('100%').layoutWeight(1)
                .onChange((v: string) => { this.query = v; this.rebuild(); })
            }.width('100%').height(42).padding({ left: 12, right: 12 })
              .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision)).borderRadius(TunBoxGeometry.controlRadius)
              .border({ width: 1, color: TunBoxColors.cardBorder(this.themeRevision) })
            Row({ space: 10 }) {
              if (this.batchMode || this.mode === 'all') {
                Text(this.batchMode ? `已勾选 ${this.pendingDeletes.length} 项` : `应用目录 · ${this.rows.length} 项`)
                  .fontSize(12).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
              } else {
                this.SelectionViewButton(false)
                this.SelectionViewButton(true)
              }
              if (!this.batchMode) {
                Button(this.changedOnly ? '查看全部' : '只看改动').fontSize(12).height(36)
                  .enabled(!this.busy && !this.needsReview && this.changeBaseline() !== null)
                  .onClick((): void => { this.changedOnly = !this.changedOnly; this.selectedOnly = false; this.rebuild(); })
              }
              Blank()
              Button(this.batchMode ? '退出批量' : '批量删除').fontSize(12).height(36)
                .fontColor(TunBoxColors.textSecondaryFor(this.themeRevision)).backgroundColor(Color.Transparent)
                .enabled(!this.busy)
                .onClick(() => this.toggleBatchMode())
            }.width('100%')
            List({ space: 8 }) {
              ForEach(this.rows, (row: RoutingRow) => {
                ListItem() { this.AppRow(row) }
              }, (row: RoutingRow) => `${row.bundleName}:${row.selected}`)
              if (this.rows.length === 0) {
                ListItem() {
                  Text(this.changedOnly ? '当前范围没有分流方向变化' : this.selectedOnly
                    ? this.query.length > 0 ? '没有符合条件的已选应用' : '还没勾选应用，点「全部应用」开始选择。'
                    : '没有匹配项，可手动添加鸿蒙包名。')
                    .fontSize(13).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision)).padding(22)
                }
              }
            }.width('100%').layoutWeight(1).scrollBar(BarState.Auto) .edgeEffect(EdgeEffect.Spring)
          .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(TunBoxGeometry.scrollFadeEdge) })
            if (this.resultText.length > 0) { Text(this.resultText).fontSize(12).fontColor(TunBoxColors.primaryFor(this.themeRevision)).width('100%') }
          }.width('100%').layoutWeight(1).padding({
            left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 8, bottom: 8
          }).width('100%')
          if (this.batchMode || this.mode !== 'all') {
            // 底部固定操作 Dock（文档 §3.3）：批量删除模式换成「删除所选」，其余入口保持原样
            Column({ space: 8 }) {
              Row({ space: 16 }) {
                Text('全选当前结果').fontSize(12).fontColor(TunBoxColors.primaryFor(this.themeRevision))
                  .onClick(() => { if (this.batchMode) { this.selectVisibleForDelete(true); } else { this.selectVisible(true); } })
                Text(this.batchMode ? '取消全选' : '取消当前结果').fontSize(12).fontColor(TunBoxColors.textSecondaryFor(this.themeRevision))
                  .onClick(() => { if (this.batchMode) { this.selectVisibleForDelete(false); } else { this.selectVisible(false); } })
                Blank()
                Text(this.batchMode ? `已勾选 ${this.pendingDeletes.length} 项` : (this.dirty ? '草稿未保存' : '无未保存更改'))
                  .fontSize(11)
                  .fontColor(this.batchMode && this.pendingDeletes.length > 0 ? TunBoxColors.danger : TunBoxColors.textMutedFor(this.themeRevision))
              }.width('100%').enabled(this.ready && !this.busy && (this.batchMode || this.mode !== 'all'))
              Row({ space: 12 }) {
                if (this.batchMode) {
                  Button(`删除所选（${this.pendingDeletes.length}）`).layoutWeight(1).height(46)
                    .fontSize(14).fontWeight(FontWeight.Bold)
                    .fontColor(this.pendingDeletes.length > 0 ? Color.White : TunBoxColors.textSecondaryFor(this.themeRevision))
                    .backgroundColor(this.pendingDeletes.length > 0 ? TunBoxColors.danger : TunBoxColors.controlTrackSoft(this.themeRevision))
                    .borderRadius(TunBoxGeometry.controlRadius)
                    .enabled(this.pendingDeletes.length > 0 && !this.busy)
                    .onClick(() => { this.deleteSelected(); })
                  Button('完成').height(46).padding({ left: 20, right: 20 })
                    .fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(TunBoxColors.primaryFor(this.themeRevision)).backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
                    .borderRadius(TunBoxGeometry.controlRadius)
                    .onClick(() => this.toggleBatchMode())
                } else {
                  Button() {
                    Row({ space: 6 }) {
                      Image($r('app.media.ic_plus')).width(16).height(16).fillColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                      Text('添加/导入应用').fontSize(14).fontWeight(FontWeight.Bold).fontColor(TunBoxColors.textOnPrimaryFor(this.themeRevision))
                    }
                  }
                  .layoutWeight(1).height(46).backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
                  .borderRadius(TunBoxGeometry.controlRadius)
                  .onClick(() => this.inputDialog.open())
                  Button('复制名单').height(46).padding({ left: 20, right: 20 })
                    .fontSize(14).fontWeight(FontWeight.Medium)
                    .fontColor(TunBoxColors.primaryFor(this.themeRevision)).backgroundColor(TunBoxColors.primaryLightFor(this.themeRevision))
                    .borderRadius(TunBoxGeometry.controlRadius)
                    .onClick(() => this.exportList())
                }
              }.width('100%').enabled(this.ready && !this.busy && (this.batchMode || this.mode !== 'all'))
            }.width('100%').padding({
              left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, top: 10, bottom: 24
            }).backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
              .border({ width: { top: 1 }, color: TunBoxColors.cardBorder(this.themeRevision) })
              .width('100%')
          }
        }
      }.width('100%').height('100%')
    }.width('100%').height('100%')
  }
}
