// Exposes the live keyboard modifier state to QML.
//
// QML only reports modifiers on key events, so an overlay cannot tell whether
// Alt was already released before it received keyboard focus. This asks the
// platform plugin, which tracks the compositor's wl_keyboard.modifiers events.
#pragma once

#include <QGuiApplication>
#include <QObject>
#include <QtQml/qqmlregistration.h>

class ModifierState : public QObject {
    Q_OBJECT
    QML_ELEMENT

public:
    using QObject::QObject;

    Q_INVOKABLE bool altHeld() const {
        return QGuiApplication::queryKeyboardModifiers().testFlag(Qt::AltModifier);
    }
};
