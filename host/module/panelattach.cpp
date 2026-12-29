// SPDX-License-Identifier: GPL-3.0-or-later
#include "panelattach.hpp"
#include <cstring>

#include <qguiapplication.h>
#include <qloggingcategory.h>
#include <qpa/qplatformnativeinterface.h>
#include <wayland-client.h>

#include "orbylis-desktop-shell-v1-client-protocol.h"

namespace {

Q_LOGGING_CATEGORY(logPanel, "orbylis.panel");

wl_display* display() {
	auto* wayland = qGuiApp->nativeInterface<QNativeInterface::QWaylandApplication>();
	return wayland == nullptr ? nullptr : wayland->display();
}

void onGlobal(void* data, wl_registry* registry, uint32_t name, const char* interface, uint32_t version) {
	if (std::strcmp(interface, orbylis_panel_attach_v1_interface.name) == 0 && version >= 1) {
		*static_cast<orbylis_panel_attach_v1**>(data) = static_cast<orbylis_panel_attach_v1*>(
		    wl_registry_bind(registry, name, &orbylis_panel_attach_v1_interface, 1)
		);
	}
}

void onGlobalRemove(void* /*data*/, wl_registry* /*registry*/, uint32_t /*name*/) {}

// Bound once, on a queue of its own so that the roundtrip does not dispatch Qt's events.
orbylis_panel_attach_v1* shell() {
	static orbylis_panel_attach_v1* bound = nullptr;
	static bool tried = false;
	if (tried || display() == nullptr) return bound;
	tried = true;

	auto* queue = wl_display_create_queue(display());
	auto* wrapper = static_cast<wl_display*>(wl_proxy_create_wrapper(display()));
	wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(wrapper), queue);
	auto* registry = wl_display_get_registry(wrapper);
	wl_proxy_wrapper_destroy(wrapper);

	static const wl_registry_listener listener = {.global = onGlobal, .global_remove = onGlobalRemove};
	wl_registry_add_listener(registry, &listener, &bound);
	wl_display_roundtrip_queue(display(), queue);
	wl_registry_destroy(registry);

	if (bound == nullptr) {
		qCWarning(logPanel) << "The compositor cannot attach surfaces to the panel.";
	}

	return bound;
}

} // namespace

void PanelAttach::setItem(QQuickItem* item) {
	if (item == this->mItem) return;
	if (this->mItem != nullptr) this->mItem->disconnect(this);
	this->mItem = item;

	if (item != nullptr) {
		QObject::connect(item, &QQuickItem::windowChanged, this, &PanelAttach::watch);
		this->watch(item->window());
	}

	emit this->itemChanged();
}

void PanelAttach::watch(QQuickWindow* window) {
	if (this->mWindow != nullptr) this->mWindow->disconnect(this);
	this->mWindow = window;
	if (window == nullptr) return;

	// frameSwapped comes from the render thread
	QObject::connect(window, &QQuickWindow::frameSwapped, this, &PanelAttach::attach, Qt::QueuedConnection);
}

void PanelAttach::attach() {
	if (this->mWindow == nullptr || !this->mWindow->isVisible() || shell() == nullptr) return;

	auto* surface = static_cast<wl_surface*>(
	    QGuiApplication::platformNativeInterface()->nativeResourceForWindow("surface", this->mWindow)
	);
	if (surface == nullptr || surface == this->mSurface) return;

	this->mSurface = surface;
	orbylis_panel_attach_v1_attach(shell(), surface);
	wl_display_flush(display());
}
