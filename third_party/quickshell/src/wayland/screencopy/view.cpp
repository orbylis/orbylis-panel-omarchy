#include "view.hpp"

#include <qnamespace.h>
#include <qobject.h>
#include <qqmlinfo.h>
#include <qquickwindow.h>
#include <qsgsimpletexturenode.h>
#include <qquickitem.h>
#include <qsize.h>
#include <qtmetamacros.h>

#include "../buffer/manager.hpp"
#include "../buffer/qsg.hpp"
#include "manager.hpp"
#include "../toplevel/qml.hpp"

namespace qs::wayland::screencopy {

ScreencopyView::ScreencopyView(QQuickItem* parent): QQuickItem(parent) {
	// A live view of a window is a new picture each second, while it is seen
	this->mPictureTimer.setInterval(1000);
	QObject::connect(&this->mPictureTimer, &QTimer::timeout, this, [this]() {
		if (this->mLive && this->isVisible()) this->fetchPicture();
	});
	this->bImplicitSize.setBinding([this] {
		auto constraint = this->bConstraintSize.value();
		auto size = this->bSourceSize.value().toSizeF();

		if (constraint.width() != 0 && constraint.height() != 0) {
			size.scale(constraint.width(), constraint.height(), Qt::KeepAspectRatio);
		} else if (constraint.width() != 0) {
			size = QSizeF(constraint.width(), size.height() / constraint.width());
		} else if (constraint.height() != 0) {
			size = QSizeF(size.width() / constraint.height(), constraint.height());
		}

		return size;
	});
}

void ScreencopyView::setCaptureSource(QObject* captureSource) {
	if (captureSource == this->mCaptureSource) return;
	auto hadContext = this->context != nullptr;
	this->destroyContext(false);

	this->mCaptureSource = captureSource;

	if (captureSource) {
		QObject::connect(
		    captureSource,
		    &QObject::destroyed,
		    this,
		    &ScreencopyView::onCaptureSourceDestroyed
		);

		if (this->completed) this->createContext();
	}

	if (!this->context && hadContext) this->update();
	emit this->captureSourceChanged();
}

void ScreencopyView::onCaptureSourceDestroyed() {
	this->mCaptureSource = nullptr;
	this->destroyContext();
}

void ScreencopyView::setPaintCursors(bool paintCursors) {
	if (paintCursors == this->mPaintCursors) return;
	this->mPaintCursors = paintCursors;
	if (this->completed && this->context) this->createContext();
	emit this->paintCursorsChanged();
}

void ScreencopyView::setLive(bool live) {
	if (live == this->mLive) return;

	if (live && !this->mLive && this->context) {
		this->context->captureFrame();
	}

	this->mLive = live;
	emit this->liveChanged();
}

quint64 ScreencopyView::orbylisAddress() const {
	auto* source = qobject_cast<toplevel::Toplevel*>(this->mCaptureSource);
	return source ? source->orbylisAddress() : 0;
}

void ScreencopyView::fetchPicture() {
	auto address = this->orbylisAddress();
	if (address == 0 || this->mFetching) return;
	this->mFetching = true;

	// Enough for the size it is shown at
	auto scale = this->window() ? this->window()->effectiveDevicePixelRatio() : 1.0;
	auto size = this->bConstraintSize.value().isEmpty() ? QSizeF(this->width(), this->height())
	                                                    : this->bConstraintSize.value();
	size = size.isEmpty() ? QSizeF(480, 300) : size * scale;

	toplevel::OrbylisWindows::picture(address, size.toSize(), this, [this, address](const QImage& picture) {
		this->mFetching = false;
		if (address != this->orbylisAddress() || picture.isNull()) return;
		this->mPicture = picture;
		this->mPictureChanged = true;
		this->setFlag(QQuickItem::ItemHasContents);
		this->bSourceSize = picture.size();
		this->bHasContent = true;
		this->update();
	});
}

void ScreencopyView::createContext() {
	this->destroyContext(false);
	if (this->orbylisAddress() != 0) {
		this->fetchPicture();
		this->mPictureTimer.start();
		return;
	}
	this->context = ScreencopyManager::createContext(this->mCaptureSource, this->mPaintCursors);

	if (!this->context) {
		qmlWarning(this) << "Capture source set to non captureable object.";
		return;
	}

	this->context->setParent(this);

	QObject::connect(
	    this->context,
	    &ScreencopyContext::stopped,
	    this,
	    &ScreencopyView::destroyContextWithUpdate
	);

	QObject::connect(
	    this->context,
	    &ScreencopyContext::frameCaptured,
	    this,
	    &ScreencopyView::onFrameCaptured
	);

	this->context->captureFrame();
}

void ScreencopyView::destroyContext(bool update) {
	auto hadContext = this->context != nullptr || !this->mPicture.isNull();
	this->mPictureTimer.stop();
	this->mPicture = QImage();
	this->mFetching = false;
	delete this->context;
	this->context = nullptr;
	this->bHasContent = false;
	this->bSourceSize = QSize();
	if (hadContext && update) this->update();
}

void ScreencopyView::captureFrame() {
	if (this->orbylisAddress() != 0) this->fetchPicture();
	else if (this->context) this->context->captureFrame();
	else qmlWarning(this) << "Cannot capture frame, as no recording context is ready.";
}

void ScreencopyView::onFrameCaptured() {
	this->setFlag(QQuickItem::ItemHasContents);
	this->update();

	const auto& frontbuffer = this->context->swapchain().frontbuffer();

	auto size = frontbuffer->size();
	if (frontbuffer->transform.flipSize()) size.transpose();

	this->bSourceSize = size;
	this->bHasContent = true;
}

void ScreencopyView::componentComplete() {
	this->QQuickItem::componentComplete();

	// Pictures need none of the graphics buffers
	if (toplevel::OrbylisWindows::inSandbox()) {
		this->onBuffersReady();
		return;
	}

	auto* bufManager = buffer::WlBufferManager::instance();
	if (!bufManager->isReady()) {
		QObject::connect(
		    bufManager,
		    &buffer::WlBufferManager::ready,
		    this,
		    &ScreencopyView::onBuffersReady
		);

		bufManager->initWindow(this->window());
	} else {
		this->onBuffersReady();
	}
}

void ScreencopyView::onBuffersReady() {
	this->completed = true;
	if (this->mCaptureSource) this->createContext();
}

QSGNode* ScreencopyView::updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* /*unused*/) {
	if (!this->mPicture.isNull()) {
		auto* node = static_cast<QSGSimpleTextureNode*>(oldNode); // NOLINT
		if (!node) {
			node = new QSGSimpleTextureNode();
			node->setOwnsTexture(true);
			this->mPictureChanged = true;
		}
		if (this->mPictureChanged) {
			node->setTexture(this->window()->createTextureFromImage(this->mPicture));
			this->mPictureChanged = false;
		}
		node->setRect(this->boundingRect());
		node->setFiltering(QSGTexture::Linear);
		return node;
	}

	if (!this->context || !this->bHasContent) {
		delete oldNode;
		this->setFlag(QQuickItem::ItemHasContents, false);
		return nullptr;
	}

	auto* node = static_cast<buffer::WlBufferQSGDisplayNode*>(oldNode); // NOLINT

	if (!node) {
		node = new buffer::WlBufferQSGDisplayNode(this->window());
	}

	auto& swapchain = this->context->swapchain();
	node->syncSwapchain(swapchain);
	node->setRect(this->boundingRect());
	node->setFiltering(QSGTexture::Linear); // NOLINT (misc-include-cleaner)

	if (this->mLive) this->context->captureFrame();
	return node;
}

void ScreencopyView::updateImplicitSize() {
	auto size = this->bImplicitSize.value();
	this->setImplicitSize(size.width(), size.height());
}

} // namespace qs::wayland::screencopy
