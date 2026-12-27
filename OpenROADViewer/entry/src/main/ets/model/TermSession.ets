import { TerminalModel } from '../common/TerminalModel';

// One shell: the PTY channel, the screen model and the size.  It lives in the
// session manager, not in the pane, so output keeps being parsed into the
// scrollback while the tab is hidden and the pane is rebuilt from the model
// when it comes back.
export class TermSession {
  tabId: string = '';
  chan: number = 0;
  cols: number = 120;
  rows: number = 40;
  model: TerminalModel = new TerminalModel();
  // Set when the shell exits: the pane shows it above the last lines.
  note: string = '';
  // The visible pane subscribes; hidden tabs leave this empty.
  onUpdate: () => void = () => {};

  feed(data: Uint8Array): void {
    this.model.feed(data);
    this.onUpdate();
  }
}
