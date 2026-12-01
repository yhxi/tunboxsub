import { TopNavBar } from '../components/TopNavBar';
import { ConnState, ConnectionOrchestrator } from '../commons/services/ConnectionOrchestrator';
import { SiteRoutingPolicy } from '../commons/services/SiteRoutingPolicy';
import { SubscriptionDomainRule } from '../commons/services/SubscriptionDomainRule';
import { SubscriptionDomainRuleStore } from '../commons/services/SubscriptionDomainRuleStore';
import { SubscriptionService } from '../commons/services/SubscriptionService';
import { ProfileRepository } from '../commons/tunbox/ProfileRepository';
import { coreBridge } from '../core/CoreBridge';
import { TunBoxColors, TunBoxGeometry } from '../theme/TunBoxTokens';
import { TunBoxTextColors } from '../theme/TextColors';

@Entry
@Component
struct SubscriptionRulesPage {
  @StorageLink('theme_revision') themeRevision: number = 0;
  @State private profileId: string = '';
  @State private profileName: string = '';
  @State private rules: SubscriptionDomainRule[] = [];
  @State private nodes: string[] = [];
  @State private domain: string = '';
  @State private suffix: boolean = false;
  @State private target: string = 'DIRECT';
  @State private editingKey: string = '';
  @State private loading: boolean = true;
  @State private saving: boolean = false;
  @State private status: string = '';

  aboutToAppear(): void { this.load(); }

  private async load(): Promise<void> {
    try {
      const params = this.getUIContext().getRouter().getParams() as Record<string, Object>;
      const id = params?.['profileId'];
      if (typeof id !== 'string' || !ProfileRepository.exists(id)) {
        this.status = '订阅配置不存在，请先刷新或导入';
        return;
      }
      this.profileId = id;
      this.profileName = SubscriptionService.instance().subscriptions.find((sub) => sub.id === id)?.name ?? '';
      this.rules = SubscriptionDomainRuleStore.load(id);
      const initial = params?.['initialDomain'];
      if (typeof initial === 'string' && SiteRoutingPolicy.domainError(initial).length === 0) {
        const domain = SiteRoutingPolicy.normalize(initial);
        const existing = this.rules.find(rule => rule.domain === domain && !rule.suffix);
        if (existing !== undefined) { this.selectRule(existing); } else { this.domain = domain; }
      }
      const base = await coreBridge.getProfileBase(ProfileRepository.pathOf(id));
      this.nodes = SubscriptionDomainRule.nodeTargets(base.config);
    } catch (_error) {
      this.status = '无法读取订阅节点，仍可添加直连规则';
    } finally {
      this.loading = false;
    }
  }

  private selectRule(rule: SubscriptionDomainRule): void {
    this.domain = rule.domain;
    this.suffix = rule.suffix;
    this.target = rule.target;
    this.editingKey = rule.key();
    this.status = '';
  }

  private clearEditor(): void {
    this.domain = '';
    this.suffix = false;
    this.target = 'DIRECT';
    this.editingKey = '';
  }

  private async saveRule(): Promise<void> {
    const error = SiteRoutingPolicy.domainError(this.domain);
    if (error.length > 0) { this.status = error; return; }
    const rule = new SubscriptionDomainRule(this.domain, this.suffix, this.target);
    if (rule.target !== 'DIRECT' && !this.nodes.includes(rule.target)) {
      this.status = '请重新选择一个可用节点';
      return;
    }
    const next = this.rules.filter((item: SubscriptionDomainRule): boolean =>
      item.key() !== this.editingKey && item.key() !== rule.key());
    next.unshift(rule);
    if (await this.commit(next)) { this.clearEditor(); }
  }

  private async deleteRule(rule: SubscriptionDomainRule): Promise<void> {
    const next = this.rules.filter((item: SubscriptionDomainRule): boolean => item.key() !== rule.key());
    if (await this.commit(next) && this.editingKey === rule.key()) { this.clearEditor(); }
  }

  private async commit(next: SubscriptionDomainRule[]): Promise<boolean> {
    if (this.saving || this.loading || this.profileId.length === 0) { return false; }
    this.saving = true;
    try {
      SubscriptionDomainRuleStore.save(this.profileId, next);
      this.rules = next;
    } catch (error) {
      this.status = `保存失败：${(error as Error).message}`;
      this.saving = false;
      return false;
    }
    try {
      const orchestrator = ConnectionOrchestrator.instance();
      if (orchestrator.state === ConnState.CONNECTED && ProfileRepository.currentId() === this.profileId) {
        this.status = '已保存，正在应用…';
        const applied = await orchestrator.reloadRulesHot('subscription-domain-rules', this.profileId);
        this.status = applied ? '已保存并更新当前配置' : '已保存，下次连接时应用';
      } else {
        this.status = '已保存，使用此订阅连接时应用';
      }
    } catch (_error) {
      this.status = '已保存，下次连接时应用';
    } finally {
      this.saving = false;
    }
    return true;
  }

  private targetOptions(): SelectOption[] {
    const direct: SelectOption[] = [{ value: '本地直连' }];
    return direct.concat(this.nodes.map((name: string): SelectOption => ({ value: name })));
  }

  @Builder
  RuleEditor() {
    Column({ space: 10 }) {
      Select([{ value: '精确域名' }, { value: '域名及子域名' }])
        .selected(this.suffix ? 1 : 0).value(this.suffix ? '域名及子域名' : '精确域名')
        .width('100%').enabled(!this.saving)
        .onSelect((index: number): void => { this.suffix = index === 1; })
      TextInput({ text: this.domain, placeholder: this.suffix ? '163.com' : 'mail.163.com' })
        .width('100%').height(44).enabled(!this.saving)
        .onChange((value: string): void => { this.domain = value; })
      Select(this.targetOptions())
        .selected(this.target === 'DIRECT' ? 0 : this.nodes.indexOf(this.target) + 1)
        .value(this.target === 'DIRECT' ? '本地直连' : this.target)
        .width('100%').enabled(!this.saving)
        .accessibilityText('出站策略')
        .onSelect((index: number): void => { this.target = index > 0 ? this.nodes[index - 1] : 'DIRECT'; })
      Row({ space: 8 }) {
        if (this.editingKey.length > 0) {
          Button('取消编辑').enabled(!this.saving).onClick((): void => this.clearEditor())
        }
        Button(this.saving ? '保存中…' : '保存并生效')
          .layoutWeight(1).enabled(!this.saving && this.domain.trim().length > 0)
          .backgroundColor(TunBoxColors.primaryFor(this.themeRevision))
          .onClick((): void => { this.saveRule(); })
      }.width('100%')
    }
    .width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  @Builder
  RuleRow(rule: SubscriptionDomainRule) {
    Row({ space: 8 }) {
      Column({ space: 4 }) {
        Text(rule.domain).fontSize(14).fontWeight(FontWeight.Medium).width('100%')
          .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
        Text(`${rule.suffix ? '域名及子域名' : '精确域名'} · ${rule.target === 'DIRECT' ? '本地直连' : rule.target}`)
          .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
        if (rule.target !== 'DIRECT' && !this.nodes.includes(rule.target)) {
          Text('目标节点不可用，规则暂未应用').fontSize(11).fontColor(TunBoxColors.danger).width('100%')
        }
      }.layoutWeight(1)
      Button('编辑').fontSize(12).enabled(!this.saving).onClick((): void => this.selectRule(rule))
      Button('删除').fontSize(12).enabled(!this.saving).onClick((): void => { this.deleteRule(rule); })
    }
    .width('100%').padding(12).borderRadius(TunBoxGeometry.cardRadius)
    .backgroundColor(TunBoxColors.surfaceCard(this.themeRevision))
  }

  build() {
    Column() {
      TopNavBar({ title: '编辑规则', hasBack: true })
      List({ space: 8 }) {
        ListItem() {
          Column({ space: 4 }) {
            if (this.profileName.length > 0) {
              Text(this.profileName).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
                .fontColor(TunBoxTextColors.primaryFor(this.themeRevision))
            }
            Text('规则模式下使用。精确域名优先于后缀规则。')
              .fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }.width('100%')
        }
        if (this.status.length > 0) {
          ListItem() {
            Text(this.status).fontSize(12).width('100%').fontColor(TunBoxTextColors.secondaryFor(this.themeRevision))
          }
        }
        if (!this.loading && this.profileId.length > 0) {
          ListItem() { this.RuleEditor() }
          ForEach(this.rules, (rule: SubscriptionDomainRule) => {
            ListItem() { this.RuleRow(rule) }
          }, (rule: SubscriptionDomainRule): string => rule.key() + ',' + rule.target)
        }
      }
      .width('100%').layoutWeight(1).scrollBar(BarState.Auto)
      .padding({ left: TunBoxGeometry.pagePadding, right: TunBoxGeometry.pagePadding, bottom: 16 })
    }
    .width('100%').height('100%')
    .backgroundColor(TunBoxColors.bgGradientStart(this.themeRevision))
  }
}
