#include "ohosintegration.h"

#include <qpa/qwindowsysteminterface.h>
#include <QtCore/QCoreApplication>
#include <QtCore/QEvent>
#include <QtCore/QDateTime>
#include <QtCore/QEventLoop>
#include <QtCore/QTimer>
#include <QtCore/QPointF>
#include <QtCore/QtMath>
#include <QtCore/QtEndian>
#include <QtCore/QDebug>
#include <QtGui/QGuiApplication>
#include <QtGui/QKeyEvent>
#include <QtGui/QPainter>
#include <QtGui/QWindow>
#include <QtGui/QScreen>
#include <private/qeventdispatcher_unix_p.h>
#include <private/qfreetypefontdatabase_p.h>

#include <cstring>

namespace {
// The integration outlives most windows, but not all of them: QPA destroys the
// platform windows and backing stores during shutdown, sometimes after the
// integration itself.  Callbacks check this pointer instead of a member.
QOhosIntegration *g_integration = nullptr;

QRect platformGeometry(QWindow *window)
{
    if (!window) {
        return QRect();
    }
    if (QPlatformWindow *handle = window->handle()) {
        return handle->geometry();
    }
    return window->geometry();
}
enum MessageType : quint8 {
    MsgHello = 'H',
    MsgFrame = 'F',
    MsgMouseMove = 'M',
    MsgMouseButton = 'B',
    MsgMouseWheel = 'W',
    MsgGesture = 'G',
    MsgKey = 'K',
    MsgClose = 'C',
    // Viewer side tab switching: pause composition while hidden, and forget
    // what the viewer has when it is shown again.
    MsgPause = 'P',
    MsgRepaint = 'R'
};

QByteArray envelope(quint8 type, const QByteArray &payload)
{
    QByteArray out;
    out.resize(5 + payload.size());
    out[0] = char(type);
    const quint32 len = quint32(payload.size());
    memcpy(out.data() + 1, &len, 4);
    if (!payload.isEmpty())
        memcpy(out.data() + 5, payload.constData(), size_t(payload.size()));
    return out;
}

Qt::KeyboardModifiers toModifiers(int mods)
{
    Qt::KeyboardModifiers m;
    if (mods & 1)
        m |= Qt::ShiftModifier;
    if (mods & 2)
        m |= Qt::ControlModifier;
    if (mods & 4)
        m |= Qt::AltModifier;
    if (mods & 8)
        m |= Qt::MetaModifier;
    return m;
}

Qt::MouseButton toMouseButton(int button)
{
    switch (button) {
    case 2:
        return Qt::RightButton;
    case 3:
        return Qt::MiddleButton;
    default:
        return Qt::LeftButton;
    }
}

int toQtKey(quint16 code, quint32 *codepoint)
{
    if (codepoint)
        *codepoint = 0;
    switch (code) {
    case 2012:
        return Qt::Key_Up;
    case 2013:
        return Qt::Key_Down;
    case 2014:
        return Qt::Key_Left;
    case 2015:
        return Qt::Key_Right;
    case 2045:
    case 2046:
        return Qt::Key_Alt;
    case 2047:
    case 2048:
        return Qt::Key_Shift;
    case 2049:
        return Qt::Key_Tab;
    case 2050:
        return Qt::Key_Space;
    case 2054:
        return Qt::Key_Return;
    case 2055:
        return Qt::Key_Backspace;
    case 2057:
        return Qt::Key_Minus;
    case 2066:
        return Qt::Key_Plus;
    case 2068:
        return Qt::Key_PageUp;
    case 2069:
        return Qt::Key_PageDown;
    case 2070:
        return Qt::Key_Escape;
    case 2071:
        return Qt::Key_Delete;
    case 2072:
    case 2073:
        return Qt::Key_Control;
    case 2076:
    case 2077:
        return Qt::Key_Meta;
    case 2081:
        return Qt::Key_Home;
    case 2082:
        return Qt::Key_End;
    default:
        break;
    }
    if (code >= 2090 && code <= 2101)
        return Qt::Key_F1 + int(code - 2090);
    // KEYCODE_A..KEYCODE_Z / KEYCODE_0..KEYCODE_9: the key itself, so that
    // shortcuts match even when the app sends no codepoint.
    if (code >= 2017 && code <= 2042)
        return Qt::Key_A + int(code - 2017);
    if (code >= 2000 && code <= 2009)
        return Qt::Key_0 + int(code - 2000);
    switch (code) {
    case 2043:
        return Qt::Key_Comma;
    case 2044:
        return Qt::Key_Period;
    case 2056:
        return Qt::Key_QuoteLeft;
    case 2057:
        return Qt::Key_Minus;
    case 2058:
        return Qt::Key_Equal;
    case 2059:
        return Qt::Key_BracketLeft;
    case 2060:
        return Qt::Key_BracketRight;
    case 2061:
        return Qt::Key_Backslash;
    case 2062:
        return Qt::Key_Semicolon;
    case 2063:
        return Qt::Key_Apostrophe;
    case 2064:
        return Qt::Key_Slash;
    default:
        break;
    }
    if (code >= 2816 && code <= 2827)
        return Qt::Key_F13 + int(code - 2816);
    return 0;
}
} // namespace

QOhosScreen::QOhosScreen(const QRect &deviceGeometry, qreal dpr)
    : m_geometry(deviceGeometry)
    , m_dpr(dpr)
{
}

QOhosWindow::QOhosWindow(QWindow *window, QOhosScreen *screen, QOhosIntegration *integration)
    : QPlatformWindow(window)
    , m_integration(integration)
    , m_screen(screen)
{
    if (m_screen)
        m_geometry = m_screen->geometry();
}

void QOhosWindow::setGeometry(const QRect &rect)
{
    QRect target = rect;
    if (m_screen && m_integration && window()->type() == Qt::Window
        && m_integration->isMainWindow(window())) {
        // The OpenROAD main window must always fill the viewer surface.
        // Otherwise Qt's smaller initial geometry leaves the rest of the
        // composited frame black until the window is maximized.
        target = m_screen->geometry();
    }
    if (m_geometry == target)
        return;
    m_geometry = target;
    QWindowSystemInterface::handleGeometryChange(window(), target);
}

void QOhosIntegration::markDirty(const QRect &rect)
{
    if (!m_screen)
        return;
    const QRect clipped = rect.intersected(m_screen->geometry());
    if (!clipped.isEmpty())
        m_dirty += clipped;
}

void QOhosIntegration::flushNow()
{
    // Qt delivers window system events from a loop that keeps draining until
    // the queue is empty, so the events posted below (expose, activate) are
    // delivered by the outer call anyway.  Flushing again from inside that
    // loop deadlocks: opening a menu creates its popup window from a mouse
    // press handler, which ends up re-entering this function.
    if (m_inFlush)
        return;
    m_inFlush = true;
    QWindowSystemInterface::flushWindowSystemEvents();
    m_inFlush = false;
}

void QOhosWindow::setVisible(bool visible)
{
    const bool wasVisible = m_visible;
    m_visible = visible;
    if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG")) {
        qInfo() << "ohos QPA: setVisible" << visible << "type" << window()->type() << geometry();
    }
    if (visible) {
        if (m_screen && m_integration && window()->type() == Qt::Window
            && m_integration->isMainWindow(window())) {
            const QRect g = m_screen->geometry();
            if (m_geometry != g) {
                m_geometry = g;
                QWindowSystemInterface::handleGeometryChange(window(), g);
            }
        }
        if (m_integration)
            if (QOhosIntegration *integration = g_integration)
                integration->markDirty(geometry());
        QWindowSystemInterface::handleExposeEvent(window(), QRegion(geometry()));
        QWindowSystemInterface::handleWindowActivated(window(), Qt::ActiveWindowFocusReason);
        if (QOhosIntegration *integration = g_integration)
            integration->flushNow();
        return;
    }
    if (wasVisible && m_integration) {
        // The composite is rebuilt from the stores, so whatever the window
        // covered comes back on its own; only the area has to be redone.
        m_integration->markDirty(geometry());
    }
}

void QOhosWindow::setWindowState(Qt::WindowStates state)
{
    m_state = state;
    if ((state & Qt::WindowFullScreen) || (state & Qt::WindowMaximized)) {
        const QRect g = m_screen->geometry();
        if (m_geometry != g) {
            m_geometry = g;
            QWindowSystemInterface::handleGeometryChange(window(), g);
        }
        QWindowSystemInterface::handleExposeEvent(window(), QRegion(g));
        if (QOhosIntegration *integration = g_integration)
            integration->flushNow();
    }
    QWindowSystemInterface::handleWindowStateChanged(window(), m_state);
}

void QOhosWindow::requestActivateWindow()
{
    QWindowSystemInterface::handleWindowActivated(window(), Qt::ActiveWindowFocusReason);
}

QOhosBackingStore::QOhosBackingStore(QWindow *window, QOhosIntegration *integration)
    : QPlatformBackingStore(window)
    , m_integration(integration)
    , m_window(window)
{
}

QOhosBackingStore::~QOhosBackingStore()
{
    // The integration may already be gone during shutdown.
    if (m_integration && g_integration == m_integration)
        m_integration->removeStore(this);
}

QPaintDevice *QOhosBackingStore::paintDevice()
{
    return &m_image;
}

void QOhosBackingStore::resize(const QSize &size, const QRegion &staticContents)
{
    Q_UNUSED(staticContents)
    if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG"))
        qInfo("ohos QPA: store resize %dx%d window %dx%d dpr %.2f", size.width(), size.height(),
              m_window ? m_window->size().width() : -1, m_window ? m_window->size().height() : -1,
              m_window && m_window->handle() ? m_window->handle()->devicePixelRatio() : -1.0);
    if (m_image.size() == size)
        return;
    // Keep what has already been painted: Qt does not repaint the whole
    // window when the platform grows the backing store.
    QImage resized(size, QImage::Format_ARGB32_Premultiplied);
    resized.fill(Qt::black);
    if (!m_image.isNull()) {
        QPainter painter(&resized);
        painter.drawImage(QPoint(0, 0), m_image);
        painter.end();
    }
    m_image = resized;
    // Redo everything: the new image is larger than what was composited.
    if (m_window && g_integration)
        g_integration->markDirty(m_window->geometry());
}

void QOhosBackingStore::flush(QWindow *window, const QRegion &region, const QPoint &offset)
{
    Q_UNUSED(window)
    if (m_image.isNull() || !m_integration)
        return;
    // Coalesce: let the integration recomposite and send at the next tick.
    // The region is in device pixels, like the image and the composite; only
    // the window position has to be added in device pixels as well (the
    // window's own geometry() is in logical units, which put a popup's dirty
    // area 2.85x too close to the top left and left stale pixels behind).
    QRegion changed = region.isEmpty() ? QRegion(m_image.rect()) : region;
    if (QOhosIntegration *integration = g_integration) {
        const QPoint origin = m_window ? platformGeometry(m_window).topLeft() : QPoint();
        Q_UNUSED(offset)
        integration->markDirty(changed.translated(origin).boundingRect());
    }
}

void QOhosIntegration::sendChangedRows(const QRect &area)
{
    if (m_frame.isNull() || m_sent.isNull() || area.isEmpty())
        return;
    const int bpl = m_frame.bytesPerLine();
    const int rowBytes = area.width() * 4;
    int runStart = -1;
    auto flushRun = [&](int last) {
        const int y = runStart;
        const int h = last - runStart + 1;
        sendFrame(area.left(),
                  y,
                  area.width(),
                  h,
                  m_frame.constScanLine(y) + area.left() * 4,
                  bpl);
        for (int row = y; row <= last; ++row) {
            memcpy(m_sent.scanLine(row) + area.left() * 4,
                   m_frame.constScanLine(row) + area.left() * 4,
                   size_t(rowBytes));
        }
        runStart = -1;
    };
    for (int y = area.top(); y <= area.bottom(); ++y) {
        const bool differs
            = m_forceFull
              || memcmp(m_frame.constScanLine(y) + area.left() * 4,
                        m_sent.constScanLine(y) + area.left() * 4,
                        size_t(rowBytes))
                   != 0;
        if (differs && runStart < 0)
            runStart = y;
        else if (!differs && runStart >= 0)
            flushRun(y - 1);
    }
    if (runStart >= 0)
        flushRun(area.bottom());
}

void QOhosIntegration::compositeAndSend()
{
    // A hidden tab has no surface, so composing would only burn CPU: the
    // dirty region keeps accumulating and the first frame after 'R' is full.
    if (m_paused)
        return;
    if (!m_screen || m_dirty.isEmpty())
        return;
    const QRect screenRect = m_screen->geometry();
    if (m_frame.size() != screenRect.size()) {
        m_frame = QImage(screenRect.size(), QImage::Format_ARGB32_Premultiplied);
        m_frame.fill(Qt::black);
        m_sent = m_frame;
    }
    if (!readyForSnapshot())
        return;
    const QRegion dirty = m_dirty;
    m_dirty = QRegion();
    QPainter painter(&m_frame);
    painter.setCompositionMode(QPainter::CompositionMode_Source);
    for (const QRect &raw : dirty) {
        const QRect area = raw.intersected(screenRect);
        if (area.isEmpty())
            continue;
        // Rebuild the area bottom up: each store keeps the pixels its window
        // last painted, so closing a dialog uncovers the main window, and a
        // window that paints after another one can never erase it.
        painter.fillRect(area, Qt::black);
        const QList<QOhosBackingStore *> stores = m_stores;
        for (QOhosBackingStore *store : stores) {
            QWindow *w = store->window();
            if (!w || !w->isVisible() || store->image().isNull())
                continue;
            const QRect win(platformGeometry(w).topLeft(), store->image().size());
            const QRect clip = area.intersected(win);
            if (clip.isEmpty())
                continue;
            const QRect source(clip.topLeft() - win.topLeft(), clip.size());
            painter.drawImage(clip.topLeft(), store->image(), source);
        }
    }
    painter.end();
    for (const QRect &raw : dirty)
        sendChangedRows(raw.intersected(screenRect));
    m_forceFull = false;
}

QOhosIntegration::QOhosIntegration(const QStringList &parameters)
{
    Q_UNUSED(parameters)
    const QByteArray portEnv = qgetenv("OPENROAD_VIEWER_PORT");
    if (!portEnv.isEmpty()) {
        bool ok = false;
        const int value = portEnv.toInt(&ok);
        if (ok && value > 0 && value < 65536)
            m_port = value;
    }
    if (qEnvironmentVariableIsEmpty("QT_QPA_FONTDIR"))
        qputenv("QT_QPA_FONTDIR", QByteArray("/system/fonts"));

}

QOhosIntegration::~QOhosIntegration()
{
    if (g_integration == this)
        g_integration = nullptr;
    if (m_socket) {
        m_socket->disconnect();
        m_socket->abort();
        m_socket->deleteLater();
        m_socket = nullptr;
    }
}

void QOhosIntegration::initialize()
{
    g_integration = this;
    m_socket = new QTcpSocket(qApp);
    m_socket->setSocketOption(QAbstractSocket::LowDelayOption, 1);
    m_socket->setSocketOption(QAbstractSocket::SendBufferSizeSocketOption, 4 << 20);
    m_socket->connectToHost(m_host, quint16(m_port));
    if (!m_socket->waitForConnected(3000))
        qFatal("ohos QPA: cannot connect to OpenROAD viewer at %s:%d: %s", qPrintable(m_host),
               m_port, qPrintable(m_socket->errorString()));

    QObject::connect(m_socket, &QTcpSocket::readyRead, qApp, [this]() { onReadyRead(); });
    QObject::connect(m_socket, &QTcpSocket::disconnected, qApp, []() {
        qWarning("ohos QPA: viewer disconnected, quitting");
        // Leave the current callback before the GUI is torn down.
        QMetaObject::invokeMethod(qApp, "quit", Qt::QueuedConnection);
    });

    // Spin a local event loop for the handshake instead of waitForReadyRead():
    // that leaves the socket notifier disabled often enough that readyRead
    // stops firing, and then every click and key press is lost while frames
    // keep flowing.
    {
        QEventLoop loop;
        m_handshakeLoop = &loop;
        // The viewer app may still be starting (loading its native renderer),
        // so give it a while before giving up: exiting here kills the GUI.
        QTimer::singleShot(15000, &loop, [this]() {
            if (!m_screen)
                qFatal("ohos QPA: timed out waiting for viewer handshake");
            }
        );
        loop.exec();
        m_handshakeLoop = nullptr;
    }
    QWindowSystemInterface::handleScreenAdded(m_screen, true);
    int fps = 30;
    if (const QByteArray fpsEnv = qgetenv("OPENROAD_VIEWER_FPS"); !fpsEnv.isEmpty()) {
        const int requested = fpsEnv.toInt();
        if (requested >= 1 && requested <= 120)
            fps = requested;
    }
    m_flushTimer = new QTimer(qApp);
    m_flushTimer->setInterval(qMax(1, 1000 / fps));
    QObject::connect(m_flushTimer, &QTimer::timeout, qApp, [this]() {
        // readyRead does not fire while a modal dialog (Find uses exec()) runs
        // its own event loop, so drain the socket from the timer as well.
        if (m_socket && m_socket->bytesAvailable() > 0)
            onReadyRead();
        compositeAndSend();
    });
    m_flushTimer->start();
    qInfo("ohos QPA: connected to viewer on port %d, screen %dx%d dpr %.2f", m_port,
          m_screen->geometry().width(), m_screen->geometry().height(),
          m_screen->devicePixelRatio());
    if (QScreen *screen = QGuiApplication::primaryScreen()) {
        qInfo("ohos QPA: QScreen logical %dx%d dpr %.2f available %dx%d",
              screen->geometry().width(), screen->geometry().height(),
              screen->devicePixelRatio(), screen->availableGeometry().width(),
              screen->availableGeometry().height());
    }
}

bool QOhosIntegration::hasCapability(Capability cap) const
{
    if (cap == RasterGLSurface)
        return false;
    return QPlatformIntegration::hasCapability(cap);
}

QPlatformWindow *QOhosIntegration::createPlatformWindow(QWindow *window) const
{
    QOhosIntegration *self = const_cast<QOhosIntegration *>(this);
    self->m_windows.append(QPointer<QWindow>(window));
    if (!self->m_window)
        self->m_window = window;
    return new QOhosWindow(window, m_screen, self);
}

QPlatformBackingStore *QOhosIntegration::createPlatformBackingStore(QWindow *window) const
{
    QOhosIntegration *self = const_cast<QOhosIntegration *>(this);
    QOhosBackingStore *store = new QOhosBackingStore(window, self);
    self->m_stores.append(store);
    return store;
}

QAbstractEventDispatcher *QOhosIntegration::createEventDispatcher() const
{
    return new QEventDispatcherUNIX;
}

namespace {
// Without a theme Qt picks a style from its built-in hints and lets that style
// size widgets with one font while the widgets paint with another, which left
// toolbar buttons shorter than their own labels (the bottom half of the button
// was dead space, so a tap under "Timing" hit the canvas instead of the
// button) and drew the scroll bar arrows as solid black blocks.  Fusion is
// self-contained: it ships its own metrics and primitives, so layout, painting
// and hit testing agree.
class QOhosTheme : public QPlatformTheme
{
public:
    QVariant themeHint(ThemeHint hint) const override
    {
        if (hint == StyleNames)
            return QStringList(QStringLiteral("Fusion"));
        return QPlatformTheme::themeHint(hint);
    }
};
} // namespace

QPlatformTheme *QOhosIntegration::createPlatformTheme(const QString &name) const
{
    Q_UNUSED(name)
    return new QOhosTheme;
}

QPlatformFontDatabase *QOhosIntegration::fontDatabase() const
{
    static QFreeTypeFontDatabase *db = nullptr;
    if (!db)
        db = new QFreeTypeFontDatabase;
    return db;
}

int QOhosIntegration::screenWidth() const
{
    return m_screen ? m_screen->geometry().width() : 0;
}

int QOhosIntegration::screenHeight() const
{
    return m_screen ? m_screen->geometry().height() : 0;
}

void QOhosIntegration::sendMessage(const QByteArray &message)
{
    if (!m_socket || m_socket->state() != QAbstractSocket::ConnectedState)
        return;
    m_socket->write(message);
    m_socket->flush();
}

bool QOhosIntegration::readyForSnapshot()
{
    if (!m_socket || m_socket->state() != QAbstractSocket::ConnectedState)
        return false;
    // Below this the kernel has accepted nearly all of the previous snapshot;
    // anything above means the viewer is still behind.
    if (m_socket->bytesToWrite() < (1 << 20))
        return true;
    // A viewer that never drains must not freeze the screen for good: send the
    // accumulated region anyway once the stream has been idle for a while.
    return m_lastFrameMs > 0
           && QDateTime::currentMSecsSinceEpoch() - m_lastFrameMs > 250;
}

void QOhosIntegration::sendFrame(int x, int y, int w, int h, const uchar *data, int stride)
{
    if (!m_socket || m_socket->state() != QAbstractSocket::ConnectedState)
        return;
    if (w <= 0 || h <= 0 || w > 65535 || h > 65535)
        return;
    if (!m_screen)
        return;
    if (m_socket->bytesToWrite() > (16 << 20))
        return;
    const QRect screenRect = m_screen->geometry();
    if (x < 0 || y < 0 || x >= screenRect.width() || y >= screenRect.height())
        return;
    w = qMin(w, screenRect.width() - x);
    h = qMin(h, screenRect.height() - y);
    const int rowBytes = w * 4;
    // Envelope (5) + frame header (16), followed by the pixel rows.
    QByteArray header(21, Qt::Uninitialized);
    char *p = header.data();
    p[0] = char(MsgFrame);
    const quint32 payloadLen = quint32(16 + rowBytes * h);
    memcpy(p + 1, &payloadLen, 4);
    const quint32 fw = quint32(screenRect.width());
    const quint32 fh = quint32(screenRect.height());
    const quint16 rx = quint16(x);
    const quint16 ry = quint16(y);
    const quint16 rw = quint16(w);
    const quint16 rh = quint16(h);
    memcpy(p + 5, &fw, 4);
    memcpy(p + 9, &fh, 4);
    memcpy(p + 13, &rx, 2);
    memcpy(p + 15, &ry, 2);
    memcpy(p + 17, &rw, 2);
    memcpy(p + 19, &rh, 2);
    m_socket->write(header);
    if (stride == rowBytes) {
        // Full-width rectangle: the backing store rows are contiguous, so the
        // pixels go out without an intermediate copy.
        m_socket->write(reinterpret_cast<const char *>(data), qint64(rowBytes) * h);
    } else {
        QByteArray rows;
        rows.resize(rowBytes * h);
        char *out = rows.data();
        for (int row = 0; row < h; ++row)
            memcpy(out + row * rowBytes, data + qint64(row) * stride, size_t(rowBytes));
        m_socket->write(rows);
    }
    m_socket->flush();
    m_lastFrameMs = QDateTime::currentMSecsSinceEpoch();
}

void QOhosIntegration::onReadyRead()
{
    if (!m_socket)
        return;
    const QByteArray chunk = m_socket->readAll();
    if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG") && chunk.size() > 0)
        qInfo("ohos QPA: read %d bytes", int(chunk.size()));
    m_buffer.append(chunk);
    while (m_buffer.size() >= 5) {
        const quint8 type = quint8(m_buffer.at(0));
        quint32 len = 0;
        memcpy(&len, m_buffer.constData() + 1, 4);
        if (quint32(m_buffer.size()) < 5 + len)
            break;
        const QByteArray payload = m_buffer.mid(5, int(len));
        m_buffer.remove(0, int(5 + len));
        handleMessage(type, payload);
    }
}

void QOhosIntegration::dismissPopupOutside(const QPointF &globalPos)
{
    // There is no window manager to close a popup when the user clicks
    // elsewhere, and Qt only closes a menu when the click is delivered to it.
    // Close it first, then let the click go to the window under the point.
    for (QWindow *window : QGuiApplication::topLevelWindows()) {
        if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG"))
            qInfo("ohos QPA: window type=%d visible=%d geom=%d,%d %dx%d",
                  int(window->type()), int(window->isVisible()),
                  window->geometry().x(), window->geometry().y(),
                  window->geometry().width(), window->geometry().height());
        if (!window->isVisible() || window->type() != Qt::Popup)
            continue;
        // globalPos is in device pixels, the window geometry in logical ones:
        // comparing them directly closed every menu as soon as it was clicked.
        if (window->geometry().contains((globalPos / m_dpr).toPoint()))
            return;
        const ulong ts = ulong(QDateTime::currentMSecsSinceEpoch());
        QWindowSystemInterface::handleKeyEvent(window, ts, QEvent::KeyPress,
                                               Qt::Key_Escape, Qt::NoModifier,
                                               QString());
        QWindowSystemInterface::handleKeyEvent(window, ts, QEvent::KeyRelease,
                                               Qt::Key_Escape, Qt::NoModifier,
                                               QString());
        return;
    }
}

void QOhosIntegration::ensureTouchDevice()
{
    if (m_touchDevice)
        return;
    // Qt only delivers native gesture events from a registered touch device.
    m_touchDevice = new QTouchDevice;
    m_touchDevice->setType(QTouchDevice::TouchScreen);
    m_touchDevice->setName(QStringLiteral("ohos pinch"));
    m_touchDevice->setCapabilities(QTouchDevice::Position);
    QWindowSystemInterface::registerTouchDevice(m_touchDevice);
}

QWindow *QOhosIntegration::targetWindow(const QPointF &globalPos)
{
    // The window under the point, topmost first.  The focused window is only a
    // fallback: an open popup keeps the focus, and routing a click outside it
    // to the popup made menus impossible to close (every click was swallowed
    // with coordinates outside the popup).
    for (int i = m_windows.size() - 1; i >= 0; --i) {
        QWindow *w = m_windows.at(i);
        if (w && w->isVisible() && platformGeometry(w).contains(globalPos.toPoint()))
            return w;
    }
    if (QWindow *focus = QGuiApplication::focusWindow()) {
        if (m_windows.contains(QPointer<QWindow>(focus)) && focus->isVisible())
            return focus;
    }
    for (int i = m_windows.size() - 1; i >= 0; --i) {
        QWindow *w = m_windows.at(i);
        if (w && w->isVisible())
            return w;
    }
    return m_window;
}

void QOhosIntegration::handleMessage(quint8 type, const QByteArray &payload)
{
    // Moves are far too frequent to log and they drown everything else.
    if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG") && type != MsgMouseMove)
        qInfo("ohos QPA: message %c len %d", char(type), payload.size());
    if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG") && type != MsgMouseMove
        && payload.size() <= 32)
        qInfo("ohos QPA:   payload %s", payload.toHex().constData());
    if (type == MsgHello) {
        handleHello(payload);
        return;
    }
    const ulong timestamp = ulong(QDateTime::currentMSecsSinceEpoch());
    if (type == MsgPause) {
        m_paused = true;
        return;
    }
    if (type == MsgRepaint) {
        // A new surface has no pixels: send every row once, even the ones the
        // old surface already had.
        m_paused = false;
        m_forceFull = true;
        if (m_screen)
            markDirty(m_screen->geometry());
        return;
    }
    // Positions travel in device pixels: QWindowSystemInterface takes native
    // coordinates and divides by the device pixel ratio itself.  Dividing here
    // as well made every click land at 1/dpr of where the finger was, which
    // also closed menu popups that the tap had just opened.
    if (type == MsgMouseMove && payload.size() >= 4) {
        qint16 x = 0;
        qint16 y = 0;
        memcpy(&x, payload.constData(), 2);
        memcpy(&y, payload.constData() + 2, 2);
        const QPointF global(x * m_scaleX, y * m_scaleY);
        // A touch drag reports both a mouse move and the touch move for the
        // same finger, and ArkUI delivers them faster than the GUI can redraw:
        // coalescing keeps the event queue short, which is what makes dragging
        // feel stuck.  The position is only dropped, never delayed.
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        if (global == m_lastPos && now - m_lastMoveMs < 100)
            return;
        if (now - m_lastMoveMs < 12)
            return;
        m_lastMoveMs = now;
        QWindow *target = targetWindow(global);
        if (!target)
            return;
        const QPointF local = global - QPointF(platformGeometry(target).topLeft());
        m_lastPos = global;
        const QPointF qtGlobal = global;
        if (target != m_lastTarget) {
            if (m_lastTarget)
                QWindowSystemInterface::handleLeaveEvent(m_lastTarget);
            QWindowSystemInterface::handleEnterEvent(target, local, qtGlobal);
            m_lastTarget = target;
        }
        QWindowSystemInterface::handleMouseEvent(target, local, qtGlobal, m_buttons,
                                                 Qt::NoButton, QEvent::MouseMove);
    } else if (type == MsgMouseButton && payload.size() >= 6) {
        const int button = quint8(payload.at(0));
        const bool pressed = payload.at(1) != 0;
        qint16 x = 0;
        qint16 y = 0;
        memcpy(&x, payload.constData() + 2, 2);
        memcpy(&y, payload.constData() + 4, 2);
        const QPointF global(x * m_scaleX, y * m_scaleY);
        const Qt::MouseButton qtButton = toMouseButton(button);
        // Drop a repeated press before anything else: a tap that opens a menu
        // arrives as a mouse press plus a synthesised touch press in the same
        // spot, and treating the second one as a click elsewhere sent Escape
        // to the popup and closed the menu the first press had just opened.
        // Qt also dereferences the pressed widget when a release arrives, and
        // the viewer can send one without a press (a dropped message, or a
        // drag cancelled by a second finger): that crashed openroad.
        if (pressed == m_buttons.testFlag(qtButton))
            return;
        // The same tap comes in twice (mouse click plus the touch it was
        // synthesised from).  The first click can close a dialog, and the
        // repeat then lands on whatever the dialog was covering — that killed
        // openroad when the second press hit the widget underneath.
        if (pressed && timestamp - ulong(m_lastReleaseMs) < 60 && global == m_lastReleasePos)
            return;
        if (pressed) {
            dismissPopupOutside(global);
        } else {
            m_lastReleaseMs = qint64(timestamp);
            m_lastReleasePos = global;
        }
        QWindow *target = targetWindow(global);
        if (!target)
            return;
        const QPointF local = global - QPointF(platformGeometry(target).topLeft());
        const QPointF qtGlobal = global;
        if (pressed)
            m_buttons |= qtButton;
        else
            m_buttons &= ~qtButton;
        if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG"))
            qInfo("ohos QPA: click btn=%d pressed=%d local=%.1f,%.1f target=%s focus=%s", button,
                  int(pressed), local.x(), local.y(),
                  target == m_window ? "main" : "popup",
                  QGuiApplication::focusWindow() == target ? "yes" : "no");
        // The button that changed must be named on release as well: Qt looks
        // up the widget that grabbed the mouse by it, and without it the
        // release went to the toolbar instead of the button, so no click.
        QWindowSystemInterface::handleMouseEvent(target, local, qtGlobal, m_buttons, qtButton,
                                                 pressed ? QEvent::MouseButtonPress
                                                         : QEvent::MouseButtonRelease);
    } else if (type == MsgMouseWheel && payload.size() >= 4) {
        qint16 dx = 0;
        qint16 dy = 0;
        memcpy(&dx, payload.constData(), 2);
        memcpy(&dy, payload.constData() + 2, 2);
        QWindow *target = targetWindow(m_lastPos);
        if (!target)
            return;
        const QPointF local = m_lastPos - QPointF(platformGeometry(target).topLeft());
        QWindowSystemInterface::handleWheelEvent(target, local, m_lastPos, QPoint(),
                                                 QPoint(int(dx) * 120, int(dy) * 120),
                                                 Qt::NoModifier, Qt::ScrollUpdate);
    } else if (type == MsgGesture && payload.size() >= 9) {
        // Pinch: phase 0/1/2 (begin/update/end) at (x, y) in vp, 'scale' is
        // the ratio since the previous event.  The GUI widgets have no native
        // gesture handler at all: the layout viewer zooms on wheel events
        // (Ctrl+wheel scrolls instead), so the pinch is turned into wheel
        // notches at the pinch centre.  Sending a zoom gesture here did
        // nothing, which is why neither a touch screen nor a touchpad could
        // zoom the layout.
        const int phase = quint8(payload.at(0));
        qint16 x = 0;
        qint16 y = 0;
        float scale = 1.0f;
        memcpy(&x, payload.constData() + 1, 2);
        memcpy(&y, payload.constData() + 3, 2);
        memcpy(&scale, payload.constData() + 5, 4);
        const QPointF global(x * m_scaleX, y * m_scaleY);
        QWindow *target = targetWindow(global);
        if (!target)
            return;
        const QPointF local = global - QPointF(platformGeometry(target).topLeft());
        // The viewer zooms around QCursor::pos(), so put the pointer at the
        // pinch centre before each step.
        QWindowSystemInterface::handleMouseEvent(target, local, global, m_buttons, Qt::NoButton,
                                                 QEvent::MouseMove);
        m_lastPos = global;
        if (phase == 0 || phase == 2) {
            m_pinchAccum = 0.0;
            return;
        }
        if (!(scale > 0.0f) || qFuzzyCompare(qreal(scale), 1.0)) {
            return;
        }
        // One notch zooms by the viewer's fixed 1.2 step: convert the pinch
        // ratio into notches and keep the remainder, so a slow pinch still
        // zooms instead of rounding away.
        m_pinchAccum += qLn(qreal(scale)) / qLn(1.2);
        const int steps = int(m_pinchAccum);
        if (steps == 0)
            return;
        m_pinchAccum -= steps;
        // The viewer zooms on Ctrl+wheel by default (a plain wheel scrolls),
        // so the synthesised wheel carries ControlModifier.
        QWindowSystemInterface::handleWheelEvent(target, local, global, QPoint(),
                                                 QPoint(0, steps * 120), Qt::ControlModifier,
                                                 Qt::ScrollUpdate);
    } else if (type == MsgKey && payload.size() >= 8) {
        quint16 code = 0;
        memcpy(&code, payload.constData(), 2);
        const bool pressed = payload.at(2) != 0;
        const int mods = quint8(payload.at(3));
        quint32 codepoint = 0;
        memcpy(&codepoint, payload.constData() + 4, 4);
        QWindow *target = QGuiApplication::focusWindow() ? QGuiApplication::focusWindow()
                                                         : m_window;
        if (!target)
            return;
        // There is no window manager to activate us: Qt drops key events for a
        // window that is not the active one, so make it active first.
        if (QGuiApplication::focusWindow() != target) {
            QWindowSystemInterface::handleWindowActivated(target, Qt::OtherFocusReason);
            if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG"))
                qInfo("ohos QPA: activated window for key");
        }
        int key = toQtKey(code, nullptr);
        QString text;
        if (codepoint > 0 && codepoint < 0x110000) {
            text = QString::fromUcs4(&codepoint, 1);
        }
        if (key == 0 && !text.isEmpty()) {
            // Letters and digits have no explicit mapping: the codepoint is the
            // Qt key too (Qt::Key_Z == 'Z'), and without a key Qt cannot match
            // shortcuts such as "Z" (zoom in) or "Shift+Z" (zoom out).
            const QChar ch = text.at(0).toUpper();
            if (ch.isLetterOrNumber()) {
                key = ch.unicode();
            }
        }
        if (key == 0 && !pressed)
            return;
        if (key == 0 && text.isEmpty())
            return;
        if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG"))
            qInfo("ohos QPA: key code=%u qtkey=%d pressed=%d text=%s mods=%d target=%s",
                  unsigned(code), key, int(pressed), qPrintable(text), int(toModifiers(mods)),
                  target == m_window ? "main" : "other");
        QWindowSystemInterface::handleKeyEvent(target, timestamp,
                                              pressed ? QEvent::KeyPress : QEvent::KeyRelease,
                                              key, toModifiers(mods), text);
    } else if (type == MsgClose) {
        qInfo("ohos QPA: viewer closed the window, quitting");
        // Quit from the event loop, not from inside the socket callback, and
        // do not touch any widget after the viewer went away: shutting down
        // while a flush runs crashed openroad (SIGSEGV on exit).
        m_socket->disconnect();
        QMetaObject::invokeMethod(qApp, "quit", Qt::QueuedConnection);
        return;
    }

    // A move is only a hover: Qt flushes it with the next event anyway, and
    // flushing here made every mouse sample cost a full synchronous round
    // trip through the GUI, which is what made dragging lag behind.
    if (type != MsgMouseMove)
        flushNow();
    if (type == MsgKey && qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG")) {
        QWindow *focus = QGuiApplication::focusWindow();
        qInfo("ohos QPA: after flush focusWindow=%s active=%d",
              focus == m_window ? "main" : (focus ? "other" : "none"),
              m_window ? int(m_window->isActive()) : -1);
    }
}

void QOhosIntegration::handleHello(const QByteArray &payload)
{
    if (payload.size() < 16)
        return;
    quint32 pxW = 0;
    quint32 pxH = 0;
    quint32 vpW = 0;
    quint32 vpH = 0;
    memcpy(&pxW, payload.constData(), 4);
    memcpy(&pxH, payload.constData() + 4, 4);
    memcpy(&vpW, payload.constData() + 8, 4);
    memcpy(&vpH, payload.constData() + 12, 4);
    if (pxW == 0 || pxH == 0)
        return;
    if (m_handshakeLoop) {
        m_handshakeLoop->quit();
    }
    // Qt lays the GUI out at the window size in logical units and paints at
    // the surface resolution, so text and wires stay sharp on a dense display
    // without the UI shrinking.  Platform geometry stays in device pixels;
    // input is converted to logical before it reaches Qt.
    const double physicalDpr = (vpW > 0) ? double(pxW) / double(vpW) : 1.0;
    // Input stays in physical pixels; only the layout is zoomed, so the same
    // variable as the VNC path can make the GUI and its text bigger without
    // moving any click.  The default is above 1 because this GUI is driven by
    // a finger: at the display's own density the menu bar is only ~14 vp tall
    // and a tap on it, or on the toolbar buttons right below, lands on the
    // neighbour far too often.
    double uiScale = 1.5;
    if (const QByteArray scaleEnv = qgetenv("OPENROAD_GUI_SCALE"); !scaleEnv.isEmpty()) {
        bool ok = false;
        const double requested = scaleEnv.toDouble(&ok);
        if (ok && requested >= 0.5 && requested <= 4.0)
            uiScale = requested;
    }
    const double dpr = physicalDpr * uiScale;
    m_scaleX = (vpW > 0) ? double(pxW) / double(vpW) : 1.0;
    m_scaleY = (vpH > 0) ? double(pxH) / double(vpH) : 1.0;
    m_dpr = dpr > 0 ? dpr : 1.0;
    // Give Qt the layout scale before the screen is announced.  The backing
    // store image carries the same factor, so the GUI is laid out in logical
    // units and painted scaled into the device-resolution image.
    // Qt builds its scale tables while the platform is starting up, so the
    // factor has to be in the environment before the main window is created.
    if (dpr > 1.0) {
        qputenv("QT_SCREEN_SCALE_FACTORS", QByteArray::number(dpr, 'g', 6));
    }
    if (qEnvironmentVariableIsSet("OPENROAD_QPA_DEBUG"))
        qInfo("ohos QPA: hello px=%ux%u vp=%ux%u dpr=%.3f", pxW, pxH, vpW, vpH, dpr);
    const QRect geometry(0, 0, int(pxW), int(pxH));
    if (!m_screen) {
        m_screen = new QOhosScreen(geometry, m_dpr);
        return;
    }
    if (m_screen->geometry() == geometry && qFuzzyCompare(m_screen->devicePixelRatio(), m_dpr)) {
        // Same size, new surface: the viewer may have lost the pixels while
        // its tab was hidden, so the next tick has to be a full frame.
        m_forceFull = true;
        m_paused = false;
        markDirty(geometry);
        return;
    }
    if (m_screen->geometry() != geometry) {
        m_screen->setGeometry(geometry);
        if (QScreen *qs = m_screen->screen())
            QWindowSystemInterface::handleScreenGeometryChange(qs, geometry, geometry);
    }
    if (m_window) {
        if (QPlatformWindow *handle = m_window->handle())
            handle->setGeometry(geometry);
        QWindowSystemInterface::handleExposeEvent(m_window, QRegion(m_window->geometry()));
        flushNow();
    }
}
