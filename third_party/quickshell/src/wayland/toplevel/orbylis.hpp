#pragma once

// Orbylis: a plugin's sandbox has no wlr foreign toplevel protocol. Windows come from the stand-in for Hyprland's
// sockets, and pictures of them from the manager outside, each only if the plugin was allowed.

#include <functional>

#include <qimage.h>
#include <qlist.h>
#include <qlocalsocket.h>
#include <qobject.h>
#include <qsize.h>
#include <qstring.h>
#include <qtimer.h>

namespace qs::wayland::toplevel {

struct OrbylisWindow {
	quint64 address = 0;
	QString appId;
	QString title;
	bool activated = false;
};

class OrbylisWindows: public QObject {
	Q_OBJECT;

public:
	using Listener = std::function<void(const QList<OrbylisWindow>&)>;

	OrbylisWindows(Listener listener, QObject* parent);

	static bool inSandbox();
	static void dispatch(const QString& command);
	// The picture is null if the plugin may not have one
	static void picture(quint64 address, QSize size, QObject* context, std::function<void(const QImage&)> done);

private:
	void refresh();

	Listener listener;
	QLocalSocket events;
	QTimer soon;
};

} // namespace qs::wayland::toplevel
