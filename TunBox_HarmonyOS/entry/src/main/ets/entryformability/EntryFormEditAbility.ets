import { UIExtensionContentSession, Want } from '@kit.AbilityKit';
import { FormEditExtensionAbility } from '@kit.FormKit';

export default class EntryFormEditAbility extends FormEditExtensionAbility {
  onSessionCreate(want: Want, session: UIExtensionContentSession): void {
    const storage = new LocalStorage();
    storage.setOrCreate('formId', `${want.parameters?.['cardId'] ?? ''}`);
    storage.setOrCreate('previewFormId', `${want.parameters?.['previewCardId'] ?? ''}`);
    storage.setOrCreate('formEditContext', this.context);
    session.loadContent('pages/FormCardEditPage', storage);
  }
}
