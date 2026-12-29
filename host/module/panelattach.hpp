// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <qobject.h>
#include <qpointer.h>
#include <qqmlintegration.h>
#include <qquickitem.h>
#include <qquickwindow.h>

struct wl_surface;

/// Makes the layer surface holding `item` part of the top panel (orbylis_panel_attach_v1.attach).
/// The request is sent after the surface has drawn, and again whenever Qt makes a new surface for the window.
class PanelAttach: public QObject {
	Q_OBJECT;
	Q_PROPERTY(QQuickItem* item READ item WRITE setItem NOTIFY itemChanged);
	QML_ELEMENT;

public:
	using QObject::QObject;
	[[nodiscard]] QQuickItem* item() const { return this->mItem; }
	void setItem(QQuickItem* item);

signals:
	void itemChanged();

private:
	void watch(QQuickWindow* window);
	void attach();

	QPointer<QQuickItem> mItem;
	QPointer<QQuickWindow> mWindow;
	wl_surface* mSurface = nullptr;
};
