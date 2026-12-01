import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { formBindingData, formProvider } from '@kit.FormKit';
import { FormCardStyle } from './FormCardStyle';
import { privateFs } from './PrivateFileStore';
import { SettingsService } from './SettingsService';

export const ROUTE_FORM_NAME = 'TunBoxRouteCard';

export class FormRouteChoice {
  readonly profileId: string;
  readonly title: string;

  constructor(profileId: string = '', title: string = '') {
    this.profileId = profileId;
    this.title = title;
  }
}

export class FormRouteData {
  routeFormId: string = '';
  routeTitle: string = '';
  routeState: string = '未连接';
  routeNode: string = '';
  routeAction: string = '绑定订阅';
  routeBusy: boolean = false;
}

export class FormRouteBinding {
  private static path(context: Context, id: string): string { return context.filesDir + '/form-route-' + id; }

  static read(context: Context, id: string): FormRouteChoice {
    if (!FormCardStyle.validId(id)) { return new FormRouteChoice(); }
    const file = privateFs.readCapped(FormRouteBinding.path(context, id), 8192);
    if (!file.ok || file.truncated) { return new FormRouteChoice(); }
    try {
      const choice = JSON.parse(file.text) as FormRouteChoice;
      if (typeof choice.profileId !== 'string' || typeof choice.title !== 'string') { return new FormRouteChoice(); }
      return new FormRouteChoice(choice.profileId, choice.title);
    } catch (_error) { return new FormRouteChoice(); }
  }

  static save(context: Context, id: string, choice: FormRouteChoice): void {
    if (!FormCardStyle.validId(id)) { throw new Error('卡片不可用'); }
    const path = FormRouteBinding.path(context, id);
    if (choice.profileId.length === 0) { FormRouteBinding.remove(context, id); return; }
    const temp = path + '.' + util.generateRandomUUID();
    try {
      privateFs.writePrivate(temp, JSON.stringify(choice));
      fs.renameSync(temp, path);
    } finally { privateFs.remove(temp); }
  }

  static remove(context: Context, id: string): void {
    if (FormCardStyle.validId(id)) { privateFs.remove(FormRouteBinding.path(context, id)); }
  }

  static data(context: Context, id: string, state: string = '未连接', node: string = '',
    activeProfile: string = '', busy: boolean = false): FormRouteData {
    const binding = FormRouteBinding.read(context, id);
    const data = new FormRouteData();
    data.routeFormId = id;
    data.routeTitle = binding.title;
    data.routeState = state;
    data.routeNode = node;
    data.routeBusy = busy;
    if (binding.profileId.length > 0) {
      if (busy) { data.routeAction = '正在切换…'; }
      else if (activeProfile === binding.profileId) { data.routeAction = '已使用此线路'; }
      else { data.routeAction = activeProfile.length > 0 || node.length > 0 ? '切换到此线路' : '连接此线路'; }
    }
    return data;
  }

  static async publish(context: Context, id: string, state: string, node: string,
    connected: boolean, busy: boolean = false): Promise<void> {
    const snapshot = connected ? await SettingsService.loadSnapshot() : null;
    const data = FormRouteBinding.data(context, id, state, connected ? node : '',
      snapshot?.phase === 'connected' ? snapshot.appliedProfileId : '', busy);
    await formProvider.updateForm(id, formBindingData.createFormBindingData(data));
  }
}
