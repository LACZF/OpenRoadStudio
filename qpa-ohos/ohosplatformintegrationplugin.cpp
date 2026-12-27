#include <qpa/qplatformintegrationplugin.h>
#include <qpa/qplatformintegrationfactory_p.h>
#include <QtCore/QStringList>

#include "ohosintegration.h"
#include "ohosplatformintegrationplugin.h"

QPlatformIntegration *QOhosPlatformIntegrationPlugin::create(const QString &key,
                                                            const QStringList &paramList)
{
    if (!key.compare(QLatin1String("ohos"), Qt::CaseInsensitive))
        return new QOhosIntegration(paramList);
    return nullptr;
}
