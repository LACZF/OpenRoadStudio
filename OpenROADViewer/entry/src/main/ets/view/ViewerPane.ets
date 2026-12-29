import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { KeyCode } from '@kit.InputKit';
import { FrameServer, LinkListener } from '../common/FrameServer';
import { SessionManager } from '../model/SessionManager';
import { RectInfo } from '../common/ViewerProtocol';
import orrender from 'liborrender.so';

const TAG: string = 'ORViewer';
// Movement (in vp) that still counts as a tap.
const TAP_SLOP: number = 8;
// Movement under this is still a click: the release is delivered at the
// touch down point so it lands on the button that was pressed.
const TAP_SNAP: number = 24;
// Two fingers closer than this are one finger reported twice, not a pinch:
// a tap on a panel became a zoom because of it.
const PINCH_MIN_DIST: number = 24;

// One OpenROAD GUI session in a tab.  The port is listened to by the session
// manager before this pane exists, so `openroad -gui` in a terminal lands
// here; the pane only attaches to the surface and forwards input.
@Component
export struct ViewerPane {
  // The port identifies the session; the server comes from the manager so a
  // pane can be reused when the active GUI tab changes.
  @Prop @Watch('onPortChanged') port: number = 0;
  private server: FrameServer = new FrameServer(0);

  @StorageLink('winW') @Watch('onWindowSize') winW: number = 0;
  @StorageLink('winH') @Watch('onWindowSize') winH: number = 0;
  @StorageLink('density') densityPx: number = 1;
  @StorageLink('viewerDebug') viewerDebug: boolean = false;

  @State status: string = 'Waiting for OpenROAD';
  @State connected: boolean = false;
  @State debugText: string = '';

  private link: LinkListener = new LinkListener();
  private controller: XComponentController = new XComponentController();
  // Framebuffer = the XComponent surface, in device pixels.
  private fbW: number = 0;
  private fbH: number = 0;
  private surfaceId: string = '';
  // Size of the XComponent in vp, from onAreaChange.
  private areaW: number = 0;
  private areaH: number = 0;
  private attached: boolean = false;
  private attachedId: string = '';
  // Last size handed to the native renderer and to the plugin: repeating it
  // would rebuild the surface and repaint the whole GUI every time.
  private helloW: number = 0;
  private helloH: number = 0;
  private vpWLast: number = 0;
  private vpHLast: number = 0;
  private pendingPresent: boolean = false;
  // The component area is reported in vp only once the layout settles, and
  // the surface size is known earlier: sending the handshake straight after
  // attaching would announce a pixel ratio of one and lay the GUI out at
  // twice its size.  Wait a beat for the area, then send.
  private helloTimer: number = -1;
  private resizeTimer: number = -1;
  private shiftDown: boolean = false;
  private ctrlDown: boolean = false;
  private altDown: boolean = false;
  private metaDown: boolean = false;
  private lastMoveMs: number = 0;
  // Two-finger pinch on the touchscreen: once a second finger lands, touch
  // events drive a zoom gesture instead of emulated mouse events until every
  // finger is up again.
  private pinchActive: boolean = false;
  private pinchLastDist: number = 0;
  private pinchX: number = 0;
  private pinchY: number = 0;
  // A tap that moves a few pixels must stay a tap: the layout would otherwise
  // pan (and a toolbar button would not be pressed and released in place).
  private touchDownX: number = 0;
  private touchDownY: number = 0;
  private touchMoved: boolean = false;
  private touchMaxDist: number = 0;
  private mouseButtonDown: boolean = false;
  // Touchpad pinch: getPinchAxisScaleValue() is the distance ratio since the
  // fingers touched, so the messages carry the ratio since the last event.
  private lastPinchScale: number = 0;

  private trace(line: string): void {
    if (!this.viewerDebug) {
      return;
    }
    this.debugText = line;
    hilog.info(0x0000, TAG, '%{public}s', line);
  }

  aboutToAppear(): void {
    this.bind();
  }

  aboutToDisappear(): void {
    this.unbind();
  }

  onPortChanged(): void {
    this.unbind();
    this.bind();
    this.surfaceId = '';
    this.attached = false;
    this.attachedId = '';
  }

  private bind(): void {
    if (this.port <= 0) {
      return;
    }
    this.server = SessionManager.instance().serverFor(this.port);
    hilog.info(0x0000, TAG, 'pane up: port %{public}d', this.port);
    this.link = this.server.addLinkListener(() => {
      this.onLinkUp();
    }, () => {
      this.connected = false;
      this.status = 'Disconnected, waiting for OpenROAD on 127.0.0.1:'
        + this.port.toString();
    });
    this.server.setFrameHandlers(
      (r: RectInfo, px: ArrayBuffer, offset: number) => {
        this.applyFrame(r, px, offset);
      },
      (count: number) => {
        if (count > 0) {
          this.requestPresent();
        }
      }
    );
    // A pane is only bound for the active tab, so whatever the plugin sent
    // while this tab was hidden went into a dead surface: start over.
    this.helloW = 0;
    this.helloH = 0;
    this.vpWLast = 0;
    this.vpHLast = 0;
    if (this.server.isConnected()) {
      this.onLinkUp();
    } else {
      this.connected = false;
      this.status = 'Waiting for OpenROAD on 127.0.0.1:' + this.port.toString();
    }
  }

  private unbind(): void {
    if (this.helloTimer >= 0) {
      clearTimeout(this.helloTimer);
      this.helloTimer = -1;
    }
    this.server.clearFrameHandlers();
    this.server.removeLinkListener(this.link);
    // Tell the plugin to stop composing: a hidden session must cost nothing
    // even if the GUI keeps repainting.
    this.server.sendPause();
  }

  private onLinkUp(): void {
    this.connected = true;
    this.status = 'Connected';
    this.retrySurface(0);
    // sendHelloNow also asks for a full repaint: the surface was just created
    // and the plugin still believes the old one has pixels.
    this.sendHelloNow();
    if (!this.helloW) {
      this.scheduleHello();
    }
  }

  // Device pixels per vp.  The display density is authoritative: the earlier
  // handshake has to go out before the component has a layout, and deriving
  // the ratio from the area then reported the surface size as if it were vp,
  // which made Qt lay the GUI out at half the intended size (tiny fonts).
  private dpr(): number {
    if (this.densityPx > 0) {
      return this.densityPx;
    }
    if (this.areaW > 0 && this.fbW > 0) {
      return this.fbW / this.areaW;
    }
    return 1;
  }

  private vpW(): number {
    if (this.fbW > 0) {
      // Floor, not round: the plugin derives the pixel ratio from this, and a
      // rounded-up vp makes the window a pixel wider than the surface, which
      // re-sends the whole frame on every tick.
      return Math.max(1, Math.floor(this.fbW / this.dpr()));
    }
    return this.areaW > 0 ? Math.round(this.areaW) : this.fbW;
  }

  private vpH(): number {
    if (this.fbH > 0) {
      return Math.max(1, Math.floor(this.fbH / this.dpr()));
    }
    return this.areaH > 0 ? Math.round(this.areaH) : this.fbH;
  }

  // Until the XComponent reports a surface size, keep asking: the first
  // attempt can happen before the surface exists.
  private retrySurface(attempt: number): void {
    if (this.attached || attempt > 40) {
      return;
    }
    this.refreshSurface();
    if (!this.attached) {
      setTimeout(() => {
        this.retrySurface(attempt + 1);
      }, 250);
    }
  }

  private scheduleHello(): void {
    if (this.helloTimer >= 0) {
      return;
    }
    this.helloTimer = setTimeout(() => {
      this.helloTimer = -1;
      if (!this.server.isConnected()) {
        return;
      }
      this.sendHelloNow();
      if (!this.helloW) {
        // Neither the surface nor the component area has a size yet: keep
        // trying, the plugin exits when no hello arrives at all.
        this.scheduleHello();
      }
    }, 200);
  }

  private sendHelloNow(): void {
    // The surface size is the truth, but the handshake must not wait for it:
    // the plugin gives up (and openroad exits) when no hello arrives.  Fall
    // back to the component area and correct it once the surface is known.
    if (this.fbW <= 0 || this.fbH <= 0) {
      const scale: number = this.dpr();
      if (this.areaW > 0 && this.areaH > 0) {
        // Component area is in vp; surface sizes use physical pixels.
        this.fbW = Math.max(1, Math.round(this.areaW * scale));
        this.fbH = Math.max(1, Math.round(this.areaH * scale));
      } else if (this.winW > 0 && this.winH > 0) {
        // WindowProperties are already in physical pixels.
        this.fbW = Math.max(1, Math.round(this.winW));
        this.fbH = Math.max(1, Math.round(this.winH));
      }
    }
    if (this.fbW <= 0 || this.fbH <= 0) {
      return;
    }
    const vpW: number = this.vpW();
    const vpH: number = this.vpH();
    if (this.fbW === this.helloW && this.fbH === this.helloH && vpW === this.vpWLast
        && vpH === this.vpHLast) {
      return;
    }
    this.helloW = this.fbW;
    this.helloH = this.fbH;
    this.vpWLast = vpW;
    this.vpHLast = vpH;
    // The GUI is rendered at the surface resolution and the viewer shows it
    // 1:1: sharp at any display size, and only damaged rows travel.
    hilog.info(0x0000, TAG, 'hello px %{public}dx%{public}d vp %{public}dx%{public}d',
      this.fbW, this.fbH, vpW, vpH);
    this.server.sendHello(this.fbW, this.fbH, vpW, vpH);
    // The surface was just created or resized: the plugin must forget what it
    // sent before and paint every row once.
    this.server.sendRepaint();
  }

  onWindowSize(): void {
    this.scheduleResizeCheck();
  }

  private scheduleResizeCheck(): void {
    if (this.resizeTimer >= 0) {
      clearTimeout(this.resizeTimer);
      this.resizeTimer = -1;
    }
    let tries: number = 0;
    const step = (): void => {
      this.refreshSurface();
      if (this.server.isConnected()) {
        this.sendHelloNow();
      }
      tries += 1;
      if (tries < 10) {
        this.resizeTimer = setTimeout(() => {
          step();
        }, 80);
      } else {
        this.resizeTimer = -1;
      }
    };
    step();
  }

  private refreshSurface(): void {
    if (this.surfaceId === '') {
      return;
    }
    let w: number = 0;
    let h: number = 0;
    try {
      const rect: SurfaceRect = this.controller.getXComponentSurfaceRect();
      w = Math.max(1, Math.round(rect.surfaceWidth));
      h = Math.max(1, Math.round(rect.surfaceHeight));
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(0x0000, TAG, 'surface rect failed %{public}d', err.code);
    }
    if (w <= 0 || h <= 0) {
      // The surface rectangle can still read as empty: attach with the area
      // instead of giving up, or nothing is ever rendered.
      if (this.areaW <= 0 || this.areaH <= 0) {
        return;
      }
      const scale: number = this.dpr();
      w = Math.max(1, Math.round(this.areaW * scale));
      h = Math.max(1, Math.round(this.areaH * scale));
      hilog.warn(0x0000, TAG, 'surface rect empty, using area %{public}dx%{public}d', w, h);
    }
    const resized: boolean = w !== this.fbW || h !== this.fbH;
    this.fbW = w;
    this.fbH = h;
    if (this.attached && this.attachedId === this.surfaceId && !resized) {
      return;
    }
    try {
      // Re-attaching keeps the native framebuffer the same size as the
      // surface; the surface id itself survives a window resize.
      this.attached = orrender.attach(this.surfaceId, w, h);
      this.attachedId = this.attached ? this.surfaceId : '';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(0x0000, TAG, 'attach failed %{public}d %{public}s', err.code, err.message);
      this.attached = false;
    }
    hilog.info(0x0000, TAG,
      'surface %{public}dx%{public}d area %{public}dx%{public}d dpr %{public}s attached=%{public}s',
      w, h, this.vpW(), this.vpH(), this.dpr().toFixed(2), this.attached.toString());
    if (resized || !this.helloW) {
      this.scheduleHello();
    }
  }

  private applyFrame(r: RectInfo, px: ArrayBuffer, offset: number): void {
    if (r.fullW <= 0 || r.fullH <= 0 || r.w <= 0 || r.h <= 0) {
      return;
    }
    if (!this.attached) {
      return;
    }
    try {
      // Straight into the native framebuffer: only these rows are copied to
      // the surface when the batch ends.
      orrender.blit(r.x, r.y, r.w, r.h, offset, r.w * 4, px);
      this.pendingPresent = true;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(0x0000, TAG, 'blit failed %{public}d %{public}s', err.code, err.message);
    }
  }

  private requestPresent(): void {
    if (!this.attached || !this.pendingPresent) {
      return;
    }
    this.pendingPresent = false;
    try {
      orrender.present();
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(0x0000, TAG, 'present failed %{public}d %{public}s', err.code, err.message);
    }
  }

  private modBits(): number {
    let m: number = 0;
    if (this.shiftDown) {
      m = m + 1;
    }
    if (this.ctrlDown) {
      m = m + 2;
    }
    if (this.altDown) {
      m = m + 4;
    }
    if (this.metaDown) {
      m = m + 8;
    }
    return m;
  }

  private isShiftCode(code: number): boolean {
    return code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT;
  }

  private isCtrlCode(code: number): boolean {
    return code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT;
  }

  private isAltCode(code: number): boolean {
    return code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT;
  }

  private isMetaCode(code: number): boolean {
    return code === KeyCode.KEYCODE_META_LEFT || code === KeyCode.KEYCODE_META_RIGHT;
  }

  private handleKey(event: KeyEvent): void {
    const pressed: boolean = event.type === KeyType.Down;
    const code: number = event.keyCode;
    if (this.isShiftCode(code)) {
      this.shiftDown = pressed;
    } else if (this.isCtrlCode(code)) {
      this.ctrlDown = pressed;
    } else if (this.isAltCode(code)) {
      this.altDown = pressed;
    } else if (this.isMetaCode(code)) {
      this.metaDown = pressed;
    }
    let cp: number = 0;
    if (pressed && event.keyText !== undefined && event.keyText.length > 0) {
      cp = event.keyText.charCodeAt(0);
    }
    if (pressed) {
      this.trace('key code=' + code + ' text="' + (event.keyText ?? '') + '" cp=' + cp);
    }
    this.server.sendKey(code, pressed, this.modBits(), cp);
  }

  private handleMouse(event: MouseEvent): void {
    // Touch input is handled by handleTouch: ArkUI also synthesises mouse
    // events for it, and delivering both made every click arrive twice.
    if (event.source === SourceType.TouchScreen) {
      return;
    }
    this.trace('mouse action=' + event.action + ' ' + event.x + ',' + event.y);
    if (event.action === MouseAction.Move) {
      const now: number = Date.now();
      if (now - this.lastMoveMs < 16) {
        return;
      }
      this.lastMoveMs = now;
      this.server.sendMouseMove(event.x, event.y);
      return;
    }
    if (event.action === MouseAction.Press || event.action === MouseAction.Release) {
      let btn: number = 1;
      if (event.button === MouseButton.Right) {
        btn = 2;
      } else if (event.button === MouseButton.Middle) {
        btn = 3;
      }
      const pressed: boolean = event.action === MouseAction.Press;
      // Never send a release for a button openroad never saw pressed: that
      // crashed it, and a lost press is a click that does nothing.
      if (pressed === this.mouseButtonDown) {
        return;
      }
      this.mouseButtonDown = pressed;
      this.server.sendMouseButton(btn, pressed, event.x, event.y);
    }
  }

  private pinchDistance(touches: TouchObject[]): number {
    if (touches.length < 2) {
      return 0;
    }
    const dx: number = touches[0].x - touches[1].x;
    const dy: number = touches[0].y - touches[1].y;
    return Math.sqrt(dx * dx + dy * dy);
  }

  private liveTouches(touches: TouchObject[]): TouchObject[] {
    // Only fingers that are still down, counted once: a lifted or hover
    // pointer in the list turned a single-finger drag into a pinch.
    const out: TouchObject[] = [];
    for (const t of touches) {
      if (t.type === TouchType.Up || t.type === TouchType.Cancel) {
        continue;
      }
      let dup: boolean = false;
      for (const o of out) {
        if (o.id === t.id) {
          dup = true;
          break;
        }
      }
      if (!dup) {
        out.push(t);
      }
    }
    return out;
  }

  private handleTouch(event: TouchEvent): void {
    if (event.source === SourceType.Mouse) {
      return;
    }
    const touches: TouchObject[] = this.liveTouches(event.touches);
    this.trace('touch type=' + event.type + ' touches=' + touches.length
      + ' changed=' + event.changedTouches.length);
    if (this.pinchActive) {
      if (touches.length >= 2) {
        const dist: number = this.pinchDistance(touches);
        this.pinchX = (touches[0].x + touches[1].x) / 2;
        this.pinchY = (touches[0].y + touches[1].y) / 2;
        if (dist > 0 && this.pinchLastDist > 0) {
          const ratio: number = dist / this.pinchLastDist;
          if (Math.abs(ratio - 1) > 0.002) {
            this.server.sendGesture(1, this.pinchX, this.pinchY, ratio);
          }
        }
        this.pinchLastDist = dist;
        return;
      }
      // 'touches' can already be empty when the last finger lifts, so the end
      // of the gesture is driven by the event type as well.
      if (touches.length === 0 || event.type === TouchType.Up
          || event.type === TouchType.Cancel) {
        this.pinchActive = false;
        this.pinchLastDist = 0;
        this.server.sendGesture(2, this.pinchX, this.pinchY, 1);
        return;
      }
    }
    if (touches.length >= 2 && this.pinchDistance(touches) >= PINCH_MIN_DIST) {
      const dist: number = this.pinchDistance(touches);
      this.pinchX = (touches[0].x + touches[1].x) / 2;
      this.pinchY = (touches[0].y + touches[1].y) / 2;
      // A second finger landed: stop emulating a left-button drag.
      this.pinchActive = true;
      this.pinchLastDist = dist;
      this.trace('pinch begin dist=' + dist.toFixed(1));
      if (this.mouseButtonDown) {
        this.mouseButtonDown = false;
        this.server.sendMouseButton(1, false, this.pinchX, this.pinchY);
      }
      this.server.sendGesture(0, this.pinchX, this.pinchY, 1);
      return;
    }
    if (this.pinchActive) {
      // 'touches' can already be empty when the last finger lifts, so the end
      // of the gesture is driven by the event type as well.
      if (touches.length === 0 || event.type === TouchType.Up
          || event.type === TouchType.Cancel) {
        this.pinchActive = false;
        this.pinchLastDist = 0;
        this.server.sendGesture(2, this.pinchX, this.pinchY, 1);
      }
      return;
    }
    // A single finger drives the mouse.  The finger that triggered the event is
    // in changedTouches; 'touches' is empty on the last Up, and returning early
    // there would leave the emulated button pressed for good.
    let t: TouchObject | undefined = undefined;
    if (event.changedTouches.length > 0) {
      t = event.changedTouches[0];
    } else if (touches.length > 0) {
      t = touches[0];
    }
    if (t === undefined) {
      return;
    }
    if (event.type === TouchType.Down) {
      if (this.mouseButtonDown) {
        // The release of a previous press never arrived: close it, or every
        // later click is dropped as a second press.
        this.mouseButtonDown = false;
        this.server.sendMouseButton(1, false, this.touchDownX, this.touchDownY);
      }
      this.touchDownX = t.x;
      this.touchDownY = t.y;
      this.touchMoved = false;
      this.touchMaxDist = 0;
      this.mouseButtonDown = true;
      this.trace('down ' + t.x + ',' + t.y);
      this.server.sendMouseButton(1, true, t.x, t.y);
    } else if (event.type === TouchType.Move) {
      if (!this.mouseButtonDown) {
        return;
      }
      const mx: number = t.x - this.touchDownX;
      const my: number = t.y - this.touchDownY;
      const md: number = Math.sqrt(mx * mx + my * my);
      if (md > this.touchMaxDist) {
        this.touchMaxDist = md;
      }
      if (!this.touchMoved) {
        if (md < TAP_SLOP) {
          return;
        }
        this.touchMoved = true;
        this.trace('drag from ' + this.touchDownX + ',' + this.touchDownY);
      }
      this.server.sendMouseMove(t.x, t.y);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (this.mouseButtonDown) {
        this.mouseButtonDown = false;
        // A short wobble must not turn a click into a drag that ends outside
        // the button: land the release where the finger went down.
        const isTap: boolean = this.touchMaxDist <= TAP_SNAP;
        const x: number = isTap ? this.touchDownX : t.x;
        const y: number = isTap ? this.touchDownY : t.y;
        if (isTap) {
          this.trace('tap ' + x + ',' + y + ' wobble=' + this.touchMaxDist.toFixed(1));
        }
        this.server.sendMouseButton(1, false, x, y);
      }
    }
  }

  private handleAxis(event: AxisEvent): void {
    // A touchpad pinch arrives as a pinch axis event; a two-finger scroll
    // arrives as scroll steps and is forwarded as a wheel.
    const pinch: number = event.getPinchAxisScaleValue();
    hilog.info(0x0000, TAG,
      'axis act=%{public}d pinch=%{public}s v=%{public}s h=%{public}s step=%{public}s src=%{public}d',
      event.action, pinch.toString(), event.getVerticalAxisValue().toString(),
      event.getHorizontalAxisValue().toString(),
      (event.scrollStep === undefined ? -1 : event.scrollStep).toString(), event.source);
    if (pinch > 0) {
      if (event.action === AxisAction.BEGIN || this.lastPinchScale <= 0) {
        this.lastPinchScale = pinch;
        this.server.sendGesture(0, event.x, event.y, 1);
        return;
      }
      if (event.action === AxisAction.END || event.action === AxisAction.CANCEL) {
        this.lastPinchScale = 0;
        this.server.sendGesture(2, event.x, event.y, 1);
        return;
      }
      const ratio: number = pinch / this.lastPinchScale;
      this.lastPinchScale = pinch;
      if (Math.abs(ratio - 1) > 0.002) {
        this.server.sendGesture(1, event.x, event.y, ratio);
      }
      return;
    }
    const s: number | undefined = event.scrollStep;
    if (s !== undefined && s !== 0) {
      this.server.sendWheel(0, s);
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      XComponent({
        id: 'orframe',
        type: XComponentType.SURFACE,
        controller: this.controller
      })
        .width('100%')
        .height('100%')
        // The axis events may be delivered to the surface itself rather than
        // to the Stack that hosts it, so both listen.
        .onAxisEvent((event: AxisEvent) => {
          this.handleAxis(event);
        })
        .onLoad(() => {
          this.surfaceId = this.controller.getXComponentSurfaceId();
          this.refreshSurface();
          this.scheduleHello();
        })
        .onAreaChange((oldValue: Area, newValue: Area) => {
          const w: number = Number(newValue.width);
          const h: number = Number(newValue.height);
          if (w > 0 && h > 0) {
            this.areaW = w;
            this.areaH = h;
            this.scheduleResizeCheck();
          }
        })
        .onDestroy(() => {
          this.attached = false;
          this.attachedId = '';
          this.surfaceId = '';
          orrender.detach();
        })

      if (this.viewerDebug) {
        Text(this.debugText)
          .fontSize(12)
          .fontColor('#00FF00')
          .backgroundColor('#AA000000')
          .padding(4)
          .position({ x: 8, y: 8 })
          .maxLines(4)
      }

      if (!this.connected) {
        Text(this.status)
          .fontSize(14)
          .fontColor('#E0E0E0')
          .backgroundColor('#66000000')
          .padding(6)
          .margin(8)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
    .clip(true)
    .focusable(true)
    .defaultFocus(true)
    .focusOnTouch(true)
    .onMouse((event: MouseEvent) => {
      this.handleMouse(event);
    })
    .onTouch((event: TouchEvent) => {
      this.handleTouch(event);
    })
    .onAxisEvent((event: AxisEvent) => {
      this.handleAxis(event);
    })
    .onKeyEvent((event: KeyEvent) => {
      this.handleKey(event);
    })
  }
}
