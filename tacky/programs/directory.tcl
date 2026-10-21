# The people directory as a program of dist/tackyd: `tackyd directory run
# ...` serves it, `tackyd directory import FILE.csv` loads a registry
# (tacky/xmpp/directory/README.md).
package require tacky::xmpp::directory
exit [tacky::xmpp::directory::main $argv]
