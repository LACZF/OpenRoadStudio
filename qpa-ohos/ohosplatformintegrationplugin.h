#pragma once

#include <qpa/qplatformintegrationplugin.h>

class QOhosPlatformIntegrationPlugin : public QPlatformIntegrationPlugin
{
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QPlatformIntegrationFactoryInterface_iid FILE "ohos.json")

public:
    QPlatformIntegration *create(const QString &key, const QStringList &paramList) override;
};
