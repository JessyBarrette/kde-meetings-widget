#include <Akonadi/CalendarBase>
#include <Akonadi/Collection>
#include <Akonadi/CollectionFetchJob>
#include <Akonadi/CollectionFetchScope>
#include <Akonadi/FetchJobCalendar>
#include <Akonadi/IncidenceChanger>

#include <KCalendarCore/Event>
#include <KCalendarCore/OccurrenceIterator>

#include <QCommandLineParser>
#include <QDate>
#include <QEventLoop>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTextDocument>
#include <QTextStream>
#include <QTimeZone>

#include <algorithm>
#include <cstdio>

using namespace KCalendarCore;

static QString stripHtml(const QString &text)
{
    if (!text.contains(QLatin1Char('<'))) {
        return text;
    }
    QTextDocument doc;
    doc.setHtml(text);
    return doc.toPlainText();
}

static void printJson(const QJsonObject &obj)
{
    QTextStream stdOut(stdout);
    stdOut << QJsonDocument(obj).toJson(QJsonDocument::Compact) << Qt::endl;
}

static int fail(const QString &message)
{
    printJson({{QStringLiteral("ok"), false}, {QStringLiteral("error"), message}});
    return 1;
}

static QJsonArray fetchCalendars()
{
    auto job = new Akonadi::CollectionFetchJob(Akonadi::Collection::root(), Akonadi::CollectionFetchJob::Recursive);
    const QStringList mimeTypes{QStringLiteral("text/calendar"), Event::eventMimeType()};
    job->fetchScope().setContentMimeTypes(mimeTypes);
    QEventLoop loop;
    QObject::connect(job, &Akonadi::CollectionFetchJob::result, &loop, &QEventLoop::quit);
    job->start();
    loop.exec();

    QJsonArray calendars;
    if (job->error() != 0) {
        return calendars;
    }
    const auto mimeTypeSet = QSet<QString>(mimeTypes.begin(), mimeTypes.end());
    const Akonadi::Collection::List collections = job->collections();
    for (const Akonadi::Collection &collection : collections) {
        const QStringList contentMimeTypes = collection.contentMimeTypes();
        const auto collectionMimeTypes = QSet<QString>(contentMimeTypes.begin(), contentMimeTypes.end());
        if (!mimeTypeSet.intersects(collectionMimeTypes)) {
            continue;
        }
        const bool writable = collection.rights() & Akonadi::Collection::CanCreateItem;
        QJsonObject obj;
        obj[QStringLiteral("id")] = collection.id();
        obj[QStringLiteral("name")] = collection.displayName();
        obj[QStringLiteral("writable")] = writable;
        calendars.append(obj);
    }
    return calendars;
}

static Akonadi::FetchJobCalendar::Ptr loadCalendar()
{
    auto calendar = Akonadi::FetchJobCalendar::Ptr(new Akonadi::FetchJobCalendar());
    QEventLoop loop;
    QObject::connect(calendar.data(), &Akonadi::FetchJobCalendar::loadFinished, &loop, &QEventLoop::quit);
    loop.exec();
    return calendar;
}

static int listMode(const QDate &fromDate, const QDate &toDate)
{
    const auto calendar = loadCalendar();
    const QTimeZone timeZone = calendar->timeZone();
    const QDateTime rangeStart(fromDate, QTime(0, 0), timeZone);
    const QDateTime rangeEnd(toDate, QTime(23, 59, 59), timeZone);

    struct Occurrence {
        Incidence::Ptr incidence;
        QDateTime start;
        QDateTime end;
    };
    QList<Occurrence> occurrences;

    // OccurrenceIterator resolves recurrence rules, EXDATEs and RECURRENCE-ID
    // overrides (moved single instances), which a raw timesInInterval() walk
    // would double-count.
    OccurrenceIterator it(*calendar, rangeStart, rangeEnd);
    while (it.hasNext()) {
        it.next();
        const Incidence::Ptr incidence = it.incidence();
        if (!incidence || incidence->type() != Incidence::TypeEvent) {
            continue;
        }
        occurrences.append({incidence, it.occurrenceStartDate(), it.occurrenceEndDate()});
    }

    std::sort(occurrences.begin(), occurrences.end(), [](const Occurrence &a, const Occurrence &b) {
        return a.start < b.start;
    });

    QJsonArray events;
    for (const Occurrence &occ : std::as_const(occurrences)) {
        QJsonObject obj;
        obj[QStringLiteral("uid")] = occ.incidence->uid();
        obj[QStringLiteral("summary")] = occ.incidence->summary();
        obj[QStringLiteral("location")] = occ.incidence->location();
        obj[QStringLiteral("description")] = stripHtml(occ.incidence->description());
        // Google Meet / conferencing links are often on the incidence URL or in
        // a custom property (e.g. X-GOOGLE-CONFERENCE) rather than the visible
        // location/description text, so surface both for link extraction.
        obj[QStringLiteral("url")] = occ.incidence->url().toString();
        QStringList customValues;
        const QMap<QByteArray, QString> customProps = occ.incidence->customProperties();
        for (auto p = customProps.constBegin(); p != customProps.constEnd(); ++p) {
            customValues << p.value();
        }
        obj[QStringLiteral("customText")] = customValues.join(QLatin1Char('\n'));
        obj[QStringLiteral("allDay")] = occ.incidence->allDay();
        obj[QStringLiteral("start")] = occ.start.toTimeZone(timeZone).toString(Qt::ISODate);
        obj[QStringLiteral("end")] = occ.end.toTimeZone(timeZone).toString(Qt::ISODate);
        obj[QStringLiteral("recurs")] = occ.incidence->recurs();
        events.append(obj);
    }

    printJson({{QStringLiteral("events"), events}, {QStringLiteral("calendars"), fetchCalendars()}});
    return 0;
}

static int addMode(const QCommandLineParser &parser)
{
    const QString summary = parser.value(QStringLiteral("summary"));
    if (summary.isEmpty()) {
        return fail(QStringLiteral("--summary is required"));
    }
    bool ok = false;
    const qlonglong collectionId = parser.value(QStringLiteral("calendar")).toLongLong(&ok);
    if (!ok) {
        return fail(QStringLiteral("--calendar <collection id> is required"));
    }
    const QDateTime start = QDateTime::fromString(parser.value(QStringLiteral("start")), Qt::ISODate);
    const QDateTime end = QDateTime::fromString(parser.value(QStringLiteral("end")), Qt::ISODate);
    if (!start.isValid() || !end.isValid()) {
        return fail(QStringLiteral("--start and --end must be ISO date-times (YYYY-MM-DDTHH:MM)"));
    }
    if (end < start) {
        return fail(QStringLiteral("end is before start"));
    }

    const auto calendar = loadCalendar();
    const QTimeZone timeZone = calendar->timeZone();

    Event::Ptr event(new Event());
    event->setDtStart(start.toTimeZone(timeZone));
    event->setDtEnd(end.toTimeZone(timeZone));
    event->setSummary(summary);
    event->setLocation(parser.value(QStringLiteral("location")));
    event->setDescription(parser.value(QStringLiteral("description")));
    event->setAllDay(parser.isSet(QStringLiteral("all-day")));

    Akonadi::IncidenceChanger *changer = calendar->incidenceChanger();
    changer->setShowDialogsOnError(false);
    changer->setDefaultCollection(Akonadi::Collection(collectionId));
    changer->setDestinationPolicy(Akonadi::IncidenceChanger::DestinationPolicyNeverAsk);

    QEventLoop loop;
    QObject::connect(calendar.data(), &Akonadi::CalendarBase::createFinished, &loop, &QEventLoop::quit);
    calendar->addEvent(event);
    loop.exec();

    if (calendar->incidence(event->uid()) == nullptr) {
        return fail(QStringLiteral("event was not created (is the calendar writable?)"));
    }
    printJson({{QStringLiteral("ok"), true}, {QStringLiteral("uid"), event->uid()}});
    return 0;
}

static int modifyMode(const QCommandLineParser &parser)
{
    const QString uid = parser.value(QStringLiteral("uid"));
    if (uid.isEmpty()) {
        return fail(QStringLiteral("--uid is required"));
    }
    const auto calendar = loadCalendar();
    Event::Ptr event = calendar->event(uid);
    if (!event) {
        return fail(QStringLiteral("no event with that uid"));
    }
    const QTimeZone timeZone = calendar->timeZone();

    if (parser.isSet(QStringLiteral("summary"))) {
        event->setSummary(parser.value(QStringLiteral("summary")));
    }
    if (parser.isSet(QStringLiteral("location"))) {
        event->setLocation(parser.value(QStringLiteral("location")));
    }
    if (parser.isSet(QStringLiteral("description"))) {
        event->setDescription(parser.value(QStringLiteral("description")));
    }
    if (parser.isSet(QStringLiteral("start"))) {
        const QDateTime start = QDateTime::fromString(parser.value(QStringLiteral("start")), Qt::ISODate);
        if (!start.isValid()) {
            return fail(QStringLiteral("--start must be an ISO date-time"));
        }
        event->setDtStart(start.toTimeZone(timeZone));
    }
    if (parser.isSet(QStringLiteral("end"))) {
        const QDateTime end = QDateTime::fromString(parser.value(QStringLiteral("end")), Qt::ISODate);
        if (!end.isValid()) {
            return fail(QStringLiteral("--end must be an ISO date-time"));
        }
        event->setDtEnd(end.toTimeZone(timeZone));
    }
    if (event->dtEnd() < event->dtStart()) {
        return fail(QStringLiteral("end is before start"));
    }

    calendar->incidenceChanger()->setShowDialogsOnError(false);

    QEventLoop loop;
    QObject::connect(calendar.data(), &Akonadi::CalendarBase::modifyFinished, &loop, &QEventLoop::quit);
    calendar->modifyIncidence(event);
    loop.exec();

    printJson({{QStringLiteral("ok"), true}, {QStringLiteral("uid"), uid}});
    return 0;
}

static int deleteMode(const QCommandLineParser &parser)
{
    const QString uid = parser.value(QStringLiteral("uid"));
    if (uid.isEmpty()) {
        return fail(QStringLiteral("--uid is required"));
    }
    const auto calendar = loadCalendar();
    Event::Ptr event = calendar->event(uid);
    if (!event) {
        return fail(QStringLiteral("no event with that uid"));
    }

    calendar->incidenceChanger()->setShowDialogsOnError(false);

    QEventLoop loop;
    QObject::connect(calendar.data(), &Akonadi::CalendarBase::deleteFinished, &loop, &QEventLoop::quit);
    calendar->deleteEvent(event);
    loop.exec();

    if (calendar->incidence(uid) != nullptr) {
        return fail(QStringLiteral("event was not deleted (is the calendar writable?)"));
    }
    printJson({{QStringLiteral("ok"), true}, {QStringLiteral("uid"), uid}});
    return 0;
}

int main(int argc, char *argv[])
{
    QGuiApplication app(argc, argv);
    QCoreApplication::setApplicationName(QStringLiteral("meetings-fetch"));

    QCommandLineParser parser;
    parser.addOption(QCommandLineOption(QStringLiteral("from"), QStringLiteral("Start date (YYYY-MM-DD)"), QStringLiteral("date")));
    parser.addOption(QCommandLineOption(QStringLiteral("to"), QStringLiteral("End date (YYYY-MM-DD)"), QStringLiteral("date")));
    parser.addOption(QCommandLineOption(QStringLiteral("add"), QStringLiteral("Create a new event")));
    parser.addOption(QCommandLineOption(QStringLiteral("modify"), QStringLiteral("Modify the event with --uid")));
    parser.addOption(QCommandLineOption(QStringLiteral("delete"), QStringLiteral("Delete the event with --uid")));
    parser.addOption(QCommandLineOption(QStringLiteral("uid"), QStringLiteral("Event unique id"), QStringLiteral("uid")));
    parser.addOption(QCommandLineOption(QStringLiteral("summary"), QStringLiteral("Event title"), QStringLiteral("text")));
    parser.addOption(QCommandLineOption(QStringLiteral("location"), QStringLiteral("Event location"), QStringLiteral("text")));
    parser.addOption(QCommandLineOption(QStringLiteral("description"), QStringLiteral("Event description"), QStringLiteral("text")));
    parser.addOption(QCommandLineOption(QStringLiteral("start"), QStringLiteral("Start date-time (ISO)"), QStringLiteral("datetime")));
    parser.addOption(QCommandLineOption(QStringLiteral("end"), QStringLiteral("End date-time (ISO)"), QStringLiteral("datetime")));
    parser.addOption(QCommandLineOption(QStringLiteral("all-day"), QStringLiteral("Create as an all-day event")));
    parser.addOption(QCommandLineOption(QStringLiteral("calendar"), QStringLiteral("Target calendar collection id (for --add)"), QStringLiteral("id")));
    parser.process(app);

    if (parser.isSet(QStringLiteral("add"))) {
        return addMode(parser);
    }
    if (parser.isSet(QStringLiteral("modify"))) {
        return modifyMode(parser);
    }
    if (parser.isSet(QStringLiteral("delete"))) {
        return deleteMode(parser);
    }

    QDate fromDate = QDate::currentDate();
    QDate toDate = fromDate.addDays(2);
    if (parser.isSet(QStringLiteral("from"))) {
        const QDate d = QDate::fromString(parser.value(QStringLiteral("from")), Qt::ISODate);
        if (d.isValid()) {
            fromDate = d;
        }
    }
    if (parser.isSet(QStringLiteral("to"))) {
        const QDate d = QDate::fromString(parser.value(QStringLiteral("to")), Qt::ISODate);
        if (d.isValid()) {
            toDate = d;
        }
    }
    return listMode(fromDate, toDate);
}
