// qx-atm.cpp -- QXmpp's own OMEMO 2 and XEP-0450 (QXmppOmemoManager,
// QXmppAtmManager), what Kaidan runs on, without a window: devices signed in
// and told what to do by files, for tests/integration/test_interop_qxmpp.tcl.
//
//   qx-atm DIR HOST PORT
//
// DIR/req-N holds one command, its words split by a tab; DIR/ack-N answers
// it: `ok` or `error`, then what it says, a line each. Nothing here decides
// about trust but QXmpp: `trust` and `distrust` are what Kaidan calls on the
// user's word (makeTrustDecisions), `scan` what it does with a code.
//
//   up NAME JID PASSWORD [LABEL]  signed in, its OMEMO device published, the
//                                 security policy TOAKAFA; says its key
//   down NAME                     signed out, its keys kept (`again` goes on)
//   again NAME
//   watch NAME JID                JID's device lists asked for and subscribed
//   keys NAME JID                 HEX LEVEL of each of JID's keys it knows
//   trust NAME JID HEX            the user verified the key
//   distrust NAME JID HEX         the user refused it
//   uri NAME JID                  a Trust Message URI of JID's keys: those
//                                 authenticated, and those refused
//   scan NAME URI                 a Trust Message URI taken; says JID
//   send NAME JID TEXT            encrypted
//   got NAME                      FROM ENCRYPTION TEXT of what came
#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QTimer>

#include <QXmppAtmManager.h>
#include <QXmppAtmTrustMemoryStorage.h>
#include <QXmppCarbonManagerV2.h>
#include <QXmppClient.h>
#include <QXmppConfiguration.h>
#include <QXmppE2eeMetadata.h>
#include <QXmppLogger.h>
#include <QXmppMessage.h>
#include <QXmppPubSubManager.h>
#include <QXmppTask.h>
#include <QXmppTrustLevel.h>
#include <QXmppUri.h>
#include <QXmppUtils.h>
#include <QXmppOmemoManager.h>
#include <QXmppOmemoMemoryStorage.h>

using namespace QXmpp;
static const QString NsOmemo2 = QStringLiteral("urn:xmpp:omemo:2");
using Answer = std::function<void(bool, QStringList)>;

static QString levelName(TrustLevel l)
{
    switch (l) {
    case TrustLevel::Undecided: return "undecided";
    case TrustLevel::AutomaticallyDistrusted: return "auto-distrusted";
    case TrustLevel::ManuallyDistrusted: return "distrusted";
    case TrustLevel::AutomaticallyTrusted: return "auto-trusted";
    case TrustLevel::ManuallyTrusted: return "trusted";
    case TrustLevel::Authenticated: return "authenticated";
    }
    return "?";
}

struct Device : QObject {
    QXmppAtmTrustMemoryStorage trust;
    QXmppOmemoMemoryStorage store;
    QXmppClient client;
    QXmppAtmManager *atm;
    QXmppOmemoManager *omemo;
    QXmppConfiguration conf;
    QStringList got;
    QFile log;
    bool fresh = true;
    Answer upCmd;

    Device(const QString &dir, const QString &name, const QString &label) : log(dir + "/qx-" + name + ".log")
    {
        (void)log.open(QIODevice::WriteOnly | QIODevice::Append);
        auto *l = new QXmppLogger(this);
        l->setLoggingType(QXmppLogger::SignalLogging);
        l->setMessageTypes(QXmppLogger::AnyMessage);
        connect(l, &QXmppLogger::message, this, [this](QXmppLogger::MessageType t, const QString &m) {
            log.write((QString::number(int(t)) + " " + m + "\n").toUtf8());
            log.flush();
        });
        client.setLogger(l);
        client.addNewExtension<QXmppPubSubManager>();
        client.addNewExtension<QXmppCarbonManagerV2>();
        atm = client.addNewExtension<QXmppAtmManager>(&trust);
        omemo = client.addNewExtension<QXmppOmemoManager>(&store);
        client.setEncryptionExtension(omemo);
        omemo->setSecurityPolicy(TrustSecurityPolicy::Toakafa);
        omemo->setNewDeviceAutoSessionBuildingEnabled(true);
        connect(&client, &QXmppClient::messageReceived, this, [this](const QXmppMessage &m) {
            if (m.body().isEmpty())
                return;
            const auto e = m.e2eeMetadata();
            got << QXmppUtils::jidToBareJid(m.from()) + "\t" + (e && e->encryption() == EncryptionMethod::Omemo2 ? "omemo2" : "none") + "\t" + m.body();
        });
        connect(&client, &QXmppClient::connected, this, [this, label] {
            if (!fresh) {
                said(true, {});
                return;
            }
            fresh = false;
            omemo->setUp(label).then(this, [this](bool ok) {
                if (!ok) {
                    said(false, { "OMEMO was not set up" });
                    return;
                }
                omemo->ownKey().then(this, [this](QByteArray k) { said(true, { QString::fromLatin1(k.toHex()) }); });
            });
        });
        connect(&client, &QXmppClient::errorOccurred, this, [this](const QXmppError &e) { said(false, { e.description }); });
    }
    void said(bool ok, QStringList lines)
    {
        if (!upCmd)
            return;
        auto c = std::exchange(upCmd, {});
        c(ok, lines);
    }
};

struct Host : QObject {
    QString dir, host;
    int port;
    QHash<QString, Device *> devs;
    QSet<QString> taken;

    void poll()
    {
        for (const auto &f : QDir(dir).entryList({ "req-*" }, QDir::Files)) {
            if (f.endsWith(".tmp") || taken.contains(f))
                continue;
            taken << f;
            QFile in(dir + "/" + f);
            if (!in.open(QIODevice::ReadOnly))
                continue;
            const auto words = QString::fromUtf8(in.readAll()).trimmed().split('\t');
            const auto ack = dir + "/ack-" + f.mid(4);
            run(words, [ack](bool ok, QStringList lines) {
                QFile out(ack + ".tmp");
                (void)out.open(QIODevice::WriteOnly);
                lines.prepend(ok ? "ok" : "error");
                out.write(lines.join('\n').toUtf8());
                out.close();
                QFile::rename(ack + ".tmp", ack);
            });
        }
    }

    void run(const QStringList &w, Answer a)
    {
        const auto cmd = w.value(0), name = w.value(1);
        if (cmd == "up") {
            auto *d = devs[name] = new Device(dir, name, w.value(4, name));
            d->conf.setJid(w.value(2) + "/qx-" + name);
            d->conf.setPassword(w.value(3));
            d->conf.setHost(host);
            d->conf.setPort(port);
            // The rig's certificate is made for the run; this is no test of TLS.
            d->conf.setIgnoreSslErrors(true);
            d->conf.setAutoReconnectionEnabled(false);
            d->upCmd = a;
            d->client.connectToServer(d->conf);
            return;
        }
        auto *d = devs.value(name);
        if (!d) {
            a(false, { "no device " + name });
            return;
        }
        const auto jid = w.value(2);
        const auto key = QByteArray::fromHex(w.value(3).toLatin1());
        if (cmd == "down") {
            d->client.disconnectFromServer();
            a(true, {});
        } else if (cmd == "again") {
            d->upCmd = a;
            d->client.connectToServer(d->conf);
        } else if (cmd == "watch") {
            d->omemo->requestDeviceLists({ jid }).then(d, [d, jid, a](auto) {
                d->omemo->subscribeToDeviceLists({ jid }).then(d, [d, jid, a](auto) {
                    d->omemo->buildMissingSessions({ jid }).then(d, [a] { a(true, {}); });
                });
            });
        } else if (cmd == "keys") {
            d->omemo->keys({ jid }).then(d, [jid, a](auto keys) {
                QStringList out;
                const auto of = keys.value(jid);
                for (auto it = of.cbegin(); it != of.cend(); ++it)
                    out << QString::fromLatin1(it.key().toHex()) + "\t" + levelName(it.value());
                a(true, out);
            });
        } else if (cmd == "trust") {
            d->atm->makeTrustDecisions(NsOmemo2, jid, { key }, {}).then(d, [a] { a(true, {}); });
        } else if (cmd == "distrust") {
            d->atm->makeTrustDecisions(NsOmemo2, jid, {}, { key }).then(d, [a] { a(true, {}); });
        } else if (cmd == "uri") {
            d->omemo->keys({ jid }).then(d, [d, jid, a](auto keys) {
                d->omemo->ownKey().then(d, [d, jid, a, keys](QByteArray own) {
                    Uri::TrustMessage t { NsOmemo2, {}, {} };
                    if (jid == d->conf.jidBare())
                        t.trustKeyIds << QString::fromLatin1(own.toHex());
                    const auto of = keys.value(jid);
                    for (auto it = of.cbegin(); it != of.cend(); ++it) {
                        if (it.value() == TrustLevel::Authenticated)
                            t.trustKeyIds << QString::fromLatin1(it.key().toHex());
                        else if (it.value() == TrustLevel::ManuallyDistrusted)
                            t.distrustKeyIds << QString::fromLatin1(it.key().toHex());
                    }
                    QXmppUri u;
                    u.setJid(jid);
                    u.setQuery(std::move(t));
                    a(true, { u.toString() });
                });
            });
        } else if (cmd == "scan") {
            const auto r = QXmppUri::fromString(jid);
            const auto *u = std::get_if<QXmppUri>(&r);
            const auto q = u ? u->query() : std::any();
            const auto *t = std::any_cast<Uri::TrustMessage>(&q);
            if (!t || t->encryption != NsOmemo2) {
                a(false, { "no Trust Message URI of OMEMO 2" });
                return;
            }
            QList<QByteArray> yes, no;
            for (const auto &k : t->trustKeyIds)
                yes << QByteArray::fromHex(k.toLatin1());
            for (const auto &k : t->distrustKeyIds)
                no << QByteArray::fromHex(k.toLatin1());
            const auto owner = u->jid();
            d->atm->makeTrustDecisions(NsOmemo2, owner, yes, no).then(d, [a, owner] { a(true, { owner }); });
        } else if (cmd == "send") {
            QXmppMessage m({}, jid, w.mid(3).join('\t'));
            m.setType(QXmppMessage::Chat);
            d->client.sendSensitive(std::move(m)).then(d, [a](SendResult r) {
                const auto *e = std::get_if<QXmppError>(&r);
                a(!e, e ? QStringList { e->description } : QStringList {});
            });
        } else if (cmd == "got") {
            a(true, d->got);
        } else {
            a(false, { "no command " + cmd });
        }
    }
};

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    if (argc != 4)
        qFatal("usage: qx-atm DIR HOST PORT");
    Host h;
    h.dir = argv[1];
    h.host = argv[2];
    h.port = atoi(argv[3]);
    QTimer t;
    QObject::connect(&t, &QTimer::timeout, &h, [&h] { h.poll(); });
    t.start(100);
    return app.exec();
}
