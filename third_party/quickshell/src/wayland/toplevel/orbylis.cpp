#include "orbylis.hpp"
#include <utility>

#include <qjsonarray.h>
#include <qjsondocument.h>
#include <qjsonobject.h>

namespace qs::wayland::toplevel {

namespace {

QString hyprlandSocket(const char* name) {
	auto signature = qEnvironmentVariable("HYPRLAND_INSTANCE_SIGNATURE");
	if (signature.isEmpty()) return QString();
	return qEnvironmentVariable("XDG_RUNTIME_DIR") + "/hypr/" + signature + "/" + name;
}

// Sends one request and hands on the whole reply, then the socket goes. A line of JSON ends the reply where the
// other side keeps the connection open.
void ask(const QString& path, const QByteArray& request, bool line, QObject* context,
         std::function<void(const QByteArray&)> done) {
	auto* socket = new QLocalSocket(context);
	auto* reply = new QByteArray();
	auto finish = [socket, reply, done]() {
		if (socket->property("finished").toBool()) return;
		socket->setProperty("finished", true);
		done(*reply);
		delete reply;
		socket->deleteLater();
	};

	QObject::connect(socket, &QLocalSocket::connected, socket, [socket, request]() { socket->write(request); });
	QObject::connect(socket, &QLocalSocket::readyRead, socket, [socket, reply, line, finish]() {
		reply->append(socket->readAll());
		if (line && reply->endsWith('\n')) finish();
	});
	QObject::connect(socket, &QLocalSocket::disconnected, socket, finish);
	QObject::connect(socket, &QLocalSocket::errorOccurred, socket, finish);
	QTimer::singleShot(5000, socket, finish);
	socket->connectToServer(path);
}

} // namespace

OrbylisWindows::OrbylisWindows(Listener listener, QObject* parent)
    : QObject(parent)
    , listener(std::move(listener)) {
	auto path = hyprlandSocket(".socket2.sock");
	if (path.isEmpty()) return;

	// Several events come together, such as a new window and its focus
	this->soon.setSingleShot(true);
	this->soon.setInterval(50);
	QObject::connect(&this->soon, &QTimer::timeout, this, &OrbylisWindows::refresh);
	QObject::connect(&this->events, &QLocalSocket::readyRead, this, [this]() {
		this->events.readAll();
		this->soon.start();
	});
	this->events.connectToServer(path, QLocalSocket::ReadOnly);
	this->refresh();
}

bool OrbylisWindows::inSandbox() { return qEnvironmentVariableIsSet("ORBYLIS_PLUGIN_LAUNCH"); }

void OrbylisWindows::refresh() {
	ask(hyprlandSocket(".socket.sock"), "j/clients", false, this, [this](const QByteArray& reply) {
		QList<OrbylisWindow> windows;
		for (const auto& entry: QJsonDocument::fromJson(reply).array()) {
			auto object = entry.toObject();
			auto address = object.value("address").toString().toULongLong(nullptr, 16);
			if (address == 0) continue;
			windows.append({
			    .address = address,
			    .appId = object.value("class").toString(),
			    .title = object.value("title").toString(),
			    .activated = object.value("focusHistoryID").toInt(1) == 0,
			});
		}
		this->listener(windows);
	});
}

void OrbylisWindows::dispatch(const QString& command) {
	auto path = hyprlandSocket(".socket.sock");
	if (path.isEmpty()) return;
	// Outlives the window it was about, so it has no owner
	ask(path, ("dispatch " + command).toUtf8(), false, nullptr, [](const QByteArray&) {});
}

void OrbylisWindows::picture(
    quint64 address,
    QSize size,
    QObject* context,
    std::function<void(const QImage&)> done
) {
	QJsonObject request {
	    {"action", "thumbnail"},
	    {"address", "0x" + QString::number(address, 16)},
	    {"width", size.width()},
	    {"height", size.height()},
	};
	auto line = QJsonDocument(request).toJson(QJsonDocument::Compact) + '\n';

	ask(qEnvironmentVariable("ORBYLIS_PLUGIN_BROKER"), line, true, context, [done](const QByteArray& reply) {
		auto result = QJsonDocument::fromJson(reply).object().value("result").toString();
		done(QImage::fromData(QByteArray::fromBase64(result.toLatin1()), "PNG"));
	});
}

} // namespace qs::wayland::toplevel
