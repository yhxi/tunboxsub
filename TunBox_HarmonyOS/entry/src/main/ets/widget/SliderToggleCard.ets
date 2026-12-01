import { ToggleCardLayout } from './ToggleCardLayout';

let sliderCardStorage = new LocalStorage();
@Entry(sliderCardStorage)
@Component
struct SliderToggleCard {
  @LocalStorageProp('stateCode') stateCode: string = 'disconnected';
  @LocalStorageProp('stateLabel') stateLabel: string = '未连接';
  @LocalStorageProp('nodeName') nodeName: string = '未选择节点';
  @LocalStorageProp('actionLabel') actionLabel: string = '连接';
  @LocalStorageProp('busy') busy: boolean = false;
  @LocalStorageProp('connectionMinutes') connectionMinutes: number = -1;
  @LocalStorageProp('proxyChainEntry') proxyChainEntry: string = '';
  @LocalStorageProp('latencyPacket') latencyPacket: string = '';

  @LocalStorageProp('accessibilityLabel') accessibilityLabel: string = 'TunboxSub，未连接，未选择节点，连接';
  @LocalStorageProp('cardStyle') cardStyle: string = 'slider';

  private sendAction(): void {
    if (this.stateCode === 'no_node') {
      postCardAction(this, {
        'action': 'router',
        'abilityName': 'EntryAbility',
        'params': { 'targetPage': 'pages/SubscriptionPage' }
      });
      return;
    }
    // call 在后台拉起持有 VPN 会话的 UIAbility，避免打开窗口。
    postCardAction(this, {
      'action': 'call',
      'abilityName': 'QuickToggleAbility',
      'params': { 'method': 'toggleVpnFromCard' }
    });
  }

  build() {
    Stack() {
      ToggleCardLayout({
        stateCode: this.stateCode,
        stateLabel: this.stateLabel,
        nodeName: this.nodeName,
        actionLabel: this.actionLabel,
        busy: this.busy,
        connectionMinutes: this.connectionMinutes,
        proxyChainEntry: this.proxyChainEntry,
        latencyPacket: this.latencyPacket,
        accessibilityLabel: this.accessibilityLabel,
        cardStyle: this.cardStyle,
        onToggle: () => { this.sendAction(); },
        onOpenHome: () => {
          postCardAction(this, {
            'action': 'router',
            'abilityName': 'EntryAbility',
            'params': { 'targetPage': 'pages/HomePage' }
          });
        },
        onOpenNodes: () => {
          postCardAction(this, {
            'action': 'router',
            'abilityName': 'EntryAbility',
            'params': { 'targetPage': 'pages/NodeSelectionPage' }
          });
        },
        onTestLatency: () => {
          postCardAction(this, {
            'action': 'message',
            'params': { 'command': 'test_node_latency', 'nodeName': this.nodeName, 'stateCode': this.stateCode }
          });
        },
        onEdit: () => {
          postCardAction(this, { 'action': 'message', 'params': { 'command': 'edit_card' } });
        }
      })
    }
    .width('100%')
    .height('100%')
  }
}
