import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { FileIoPrivateFs } from './PrivateFileStore';

const fileStore = new FileIoPrivateFs();
export const FORM_EDIT_ABILITY = 'EntryFormEditAbility';
export const EDITED_FORM_ID = 'ohos.extra.param.key.edit_form_id';

export class FormCardStyle {
  static defaultStyle(formName: string): string {
    switch (formName) {
      case 'TunBoxToggleCard': return 'classic';
      case 'TunBoxPowerToggleCard': return 'power';
      case 'TunBoxSliderToggleCard': return 'slider';
      default: return '';
    }
  }

  static validId(formId: string): boolean {
    return /^\d{1,20}$/.test(formId);
  }

  static read(context: Context, formId: string, formName: string): string {
    const defaultStyle = FormCardStyle.defaultStyle(formName);
    if (defaultStyle.length === 0 || !FormCardStyle.validId(formId)) {
      return defaultStyle;
    }
    const saved = fileStore.readCapped(FormCardStyle.path(context, formId), 8);
    return saved.ok && !saved.truncated && FormCardStyle.validStyle(saved.text) ? saved.text : defaultStyle;
  }

  static save(context: Context, formId: string, style: string): void {
    if (!FormCardStyle.validId(formId) || !FormCardStyle.validStyle(style)) {
      throw new Error('Invalid card style or ID');
    }
    const destination = FormCardStyle.path(context, formId);
    const temporary = destination + '.' + util.generateRandomUUID();
    try {
      fileStore.writePrivate(temporary, style);
      fs.renameSync(temporary, destination);
    } finally {
      fileStore.remove(temporary);
    }
  }

  static remove(context: Context, formId: string): void {
    if (FormCardStyle.validId(formId)) {
      fileStore.remove(FormCardStyle.path(context, formId));
    }
  }

  private static validStyle(style: string): boolean {
    return style === 'classic' || style === 'power' || style === 'slider';
  }

  private static path(context: Context, formId: string): string {
    return `${context.filesDir}/form-style-${formId}`;
  }
}
