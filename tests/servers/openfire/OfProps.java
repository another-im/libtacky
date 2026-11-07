// OfProps -- writes Openfire system properties straight into its embedded
// HSQLDB while the server is down (tests/servers/with_openfire.sh).
//
//   java -cp /opt/openfire/lib/hsqldb.jar:/opt/ofprops OfProps DB < props
//
// DB is the database's path without extension
// (/opt/openfire/embedded-db/openfire); props holds key=value lines (blank
// lines and # comments skipped). Every key is replaced, unencrypted.
//
// Why not openfire.xml: Openfire moves an XML property into the database
// only for keys a SystemProperty declares, and many it reads by
// JiveGlobals.getProperty alone (the component secret, the REST API
// plugin's switch and secret) never move; the database is the one place
// every key is read from.
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;

public class OfProps {
    public static void main(String[] args) throws Exception {
        String url = "jdbc:hsqldb:file:" + args[0] + ";ifexists=true";
        try (Connection c = DriverManager.getConnection(url, "sa", "");
             BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8))) {
            PreparedStatement del = c.prepareStatement("DELETE FROM ofProperty WHERE name = ?");
            PreparedStatement ins = c.prepareStatement(
                "INSERT INTO ofProperty (name, propValue, encrypted) VALUES (?, ?, 0)");
            String line;
            int n = 0;
            while ((line = in.readLine()) != null) {
                line = line.trim();
                if (line.isEmpty() || line.startsWith("#")) continue;
                int eq = line.indexOf('=');
                if (eq <= 0) throw new IllegalArgumentException("not key=value: " + line);
                String k = line.substring(0, eq).trim(), v = line.substring(eq + 1).trim();
                del.setString(1, k);
                del.executeUpdate();
                ins.setString(1, k);
                ins.setString(2, v);
                ins.executeUpdate();
                n++;
            }
            c.createStatement().execute("SHUTDOWN");
            System.out.println("OfProps: " + n + " properties written");
        }
    }
}
