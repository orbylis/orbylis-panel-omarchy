#include "qml.hpp"

#include <qguiapplication.h>
#include <qlist.h>
#include <qobject.h>
#include <qtmetamacros.h>

#include "../../core/model.hpp"
#include "../../core/qmlglobal.hpp"
#include "../../core/qmlscreen.hpp"
#include "../../core/util.hpp"
#include "../../window/proxywindow.hpp"
#include "../output_tracking.hpp"
#include "wlr_toplevel.hpp"

namespace qs::wayland::toplevel {

Toplevel::Toplevel(wlr::ToplevelHandle* handle, QObject* parent): QObject(parent), handle(handle) {
	// clang-format off
	QObject::connect(handle, &wlr::ToplevelHandle::closed, this, &Toplevel::onClosed);
	QObject::connect(handle, &wlr::ToplevelHandle::appIdChanged, this, &Toplevel::appIdChanged);
	QObject::connect(handle, &wlr::ToplevelHandle::titleChanged, this, &Toplevel::titleChanged);
	QObject::connect(handle, &wlr::ToplevelHandle::parentChanged, this, &Toplevel::parentChanged);
	QObject::connect(handle, &wlr::ToplevelHandle::activatedChanged, this, &Toplevel::activatedChanged);
	QObject::connect(&handle->visibleScreens, &WlOutputTracker::screenAdded, this, &Toplevel::screensChanged);
	QObject::connect(&handle->visibleScreens, &WlOutputTracker::screenRemoved, this, &Toplevel::screensChanged);
	QObject::connect(handle, &wlr::ToplevelHandle::maximizedChanged, this, &Toplevel::maximizedChanged);
	QObject::connect(handle, &wlr::ToplevelHandle::minimizedChanged, this, &Toplevel::minimizedChanged);
	QObject::connect(handle, &wlr::ToplevelHandle::fullscreenChanged, this, &Toplevel::fullscreenChanged);
	// clang-format on
}

void Toplevel::onClosed() {
	emit this->closed();
	delete this;
}

void Toplevel::update(const OrbylisWindow& window) {
	auto old = this->window;
	this->window = window;
	if (old.appId != window.appId) emit this->appIdChanged();
	if (old.title != window.title) emit this->titleChanged();
	if (old.activated != window.activated) emit this->activatedChanged();
}

void Toplevel::activate() {
	if (this->handle) this->handle->activate();
	else OrbylisWindows::dispatch("focuswindow address:0x" + QString::number(this->window.address, 16));
}

void Toplevel::close() {
	if (this->handle) this->handle->close();
	else OrbylisWindows::dispatch("closewindow address:0x" + QString::number(this->window.address, 16));
}

QString Toplevel::appId() const { return this->handle ? this->handle->appId() : this->window.appId; }
QString Toplevel::title() const { return this->handle ? this->handle->title() : this->window.title; }

Toplevel* Toplevel::parent() const {
	return this->handle ? ToplevelManager::instance()->forImpl(this->handle->parent()) : nullptr;
}

bool Toplevel::activated() const { return this->handle ? this->handle->activated() : this->window.activated; }

QList<QuickshellScreenInfo*> Toplevel::screens() const {
	QList<QuickshellScreenInfo*> screens;

	if (!this->handle) {
		// Which monitor a window is on is not told: it is offered to each
		for (auto* screen: QGuiApplication::screens()) {
			screens.push_back(QuickshellTracked::instance()->screenInfo(screen));
		}
		return screens;
	}

	for (auto* screen: this->handle->visibleScreens.screens()) {
		screens.push_back(QuickshellTracked::instance()->screenInfo(screen));
	}

	return screens;
}

bool Toplevel::maximized() const { return this->handle && this->handle->maximized(); }
void Toplevel::setMaximized(bool maximized) {
	if (this->handle) this->handle->setMaximized(maximized);
}

bool Toplevel::minimized() const { return this->handle && this->handle->minimized(); }
void Toplevel::setMinimized(bool minimized) {
	if (this->handle) this->handle->setMinimized(minimized);
}

bool Toplevel::fullscreen() const { return this->handle && this->handle->fullscreen(); }
void Toplevel::setFullscreen(bool fullscreen) {
	if (this->handle) this->handle->setFullscreen(fullscreen);
}

void Toplevel::fullscreenOn(QuickshellScreenInfo* screen) {
	auto* qscreen = screen != nullptr ? screen->screen : nullptr;
	if (this->handle) this->handle->fullscreenOn(qscreen);
}

void Toplevel::setRectangle(QObject* window, QRect rect) {
	if (!this->handle) return;

	auto* proxyWindow = ProxyWindowBase::forObject(window);

	if (proxyWindow != this->rectWindow) {
		if (this->rectWindow != nullptr) {
			QObject::disconnect(this->rectWindow, nullptr, this, nullptr);
		}

		this->rectWindow = proxyWindow;

		if (proxyWindow != nullptr) {
			QObject::connect(
			    proxyWindow,
			    &QObject::destroyed,
			    this,
			    &Toplevel::onRectangleProxyDestroyed
			);

			QObject::connect(
			    proxyWindow,
			    &ProxyWindowBase::windowConnected,
			    this,
			    &Toplevel::onRectangleProxyConnected
			);
		}
	}

	this->rectangle = rect;
	this->handle->setRectangle(proxyWindow ? proxyWindow->backingWindow() : nullptr, rect);
}

void Toplevel::unsetRectangle() { this->setRectangle(nullptr, QRect()); }

void Toplevel::onRectangleProxyConnected() {
	this->handle->setRectangle(this->rectWindow->backingWindow(), this->rectangle);
}

void Toplevel::onRectangleProxyDestroyed() {
	this->rectWindow = nullptr;
	this->rectangle = QRect();
}

ToplevelManager::ToplevelManager() {
	if (OrbylisWindows::inSandbox()) {
		new OrbylisWindows([this](const QList<OrbylisWindow>& windows) { this->sync(windows); }, this);
		return;
	}

	auto* manager = wlr::ToplevelManager::instance();

	QObject::connect(
	    manager,
	    &wlr::ToplevelManager::toplevelReady,
	    this,
	    &ToplevelManager::onToplevelReady
	);

	for (auto* handle: manager->readyToplevels()) {
		this->onToplevelReady(handle);
	}
}

Toplevel* ToplevelManager::forImpl(wlr::ToplevelHandle* impl) const {
	if (impl == nullptr) return nullptr;

	for (auto* toplevel: this->mToplevels.valueList()) {
		if (toplevel->handle == impl) return toplevel;
	}

	return nullptr;
}

ObjectModel<Toplevel>* ToplevelManager::toplevels() { return &this->mToplevels; }

Toplevel* ToplevelManager::forAddress(quint64 address) const {
	for (auto* toplevel: this->mToplevels.valueList()) {
		if (!toplevel->handle && toplevel->window.address == address) return toplevel;
	}

	return nullptr;
}

void ToplevelManager::sync(const QList<OrbylisWindow>& windows) {
	auto there = [&windows](quint64 address) {
		for (const auto& window: windows) {
			if (window.address == address) return true;
		}
		return false;
	};

	const auto known = this->mToplevels.valueList();
	for (auto* toplevel: known) {
		if (there(toplevel->window.address)) continue;
		emit toplevel->closed();
		if (toplevel == this->mActiveToplevel) this->setActiveToplevel(nullptr);
		this->mToplevels.removeObject(toplevel);
		toplevel->deleteLater();
	}

	for (const auto& window: windows) {
		auto* toplevel = this->forAddress(window.address);
		if (toplevel) {
			toplevel->update(window);
		} else {
			toplevel = new Toplevel(window, this);
			QObject::connect(toplevel, &Toplevel::activatedChanged, this, &ToplevelManager::onToplevelActiveChanged);
			if (toplevel->activated()) this->setActiveToplevel(toplevel);
			this->mToplevels.insertObject(toplevel);
		}
	}
}

void ToplevelManager::onToplevelReady(wlr::ToplevelHandle* handle) {
	auto* toplevel = new Toplevel(handle, this);

	// clang-format off
	QObject::connect(toplevel, &Toplevel::closed, this, &ToplevelManager::onToplevelClosed);
	QObject::connect(toplevel, &Toplevel::activatedChanged, this, &ToplevelManager::onToplevelActiveChanged);
	// clang-format on

	if (toplevel->activated()) this->setActiveToplevel(toplevel);
	this->mToplevels.insertObject(toplevel);
}

void ToplevelManager::onToplevelActiveChanged() {
	auto* toplevel = qobject_cast<Toplevel*>(this->sender());
	if (toplevel->activated()) {
		this->setActiveToplevel(toplevel);
	} else if (toplevel == this->mActiveToplevel) {
		this->setActiveToplevel(nullptr);
	}
}

void ToplevelManager::onToplevelClosed() {
	auto* toplevel = qobject_cast<Toplevel*>(this->sender());
	if (toplevel == this->mActiveToplevel) this->setActiveToplevel(nullptr);
	this->mToplevels.removeObject(toplevel);
}

DEFINE_MEMBER_GETSET(ToplevelManager, activeToplevel, setActiveToplevel);

ToplevelManager* ToplevelManager::instance() {
	static auto* instance = new ToplevelManager(); // NOLINT
	return instance;
}

ToplevelManagerQml::ToplevelManagerQml(QObject* parent): QObject(parent) {
	QObject::connect(
	    ToplevelManager::instance(),
	    &ToplevelManager::activeToplevelChanged,
	    this,
	    &ToplevelManagerQml::activeToplevelChanged
	);
}

ObjectModel<Toplevel>* ToplevelManagerQml::toplevels() {
	return ToplevelManager::instance()->toplevels();
}

Toplevel* ToplevelManagerQml::activeToplevel() {
	return ToplevelManager::instance()->activeToplevel();
}

} // namespace qs::wayland::toplevel
