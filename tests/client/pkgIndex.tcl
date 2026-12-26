set dir [file dirname [info script]]
package ifneeded tacky::testwait 0.1 [list source [file join $dir wait.tcl]]
package ifneeded tacky::testhelpers 0.1 [list source [file join $dir helpers.tcl]]
# Replacing, wrapping and tracing a tacky::type's methods (mock_method.tcl).
package ifneeded tacky::testhelpers::mock 0.1 [list source [file join $dir mock_method.tcl]]
package ifneeded tacky::mockconn 0.1 [list source [file join $dir mock_conn.tcl]]
package ifneeded tacky::mockrtc 0.1 [list source [file join $dir mock_rtc.tcl]]
package ifneeded tacky::callshelpers 0.1 [list source [file join $dir calls_helpers.tcl]]
package ifneeded tacky::omemoharness 0.1 [list source [file join $dir omemo_harness.tcl]]
package ifneeded tacky::xmlpeer 0.1 [list source [file join $dir xmlpeer.tcl]]
package ifneeded tacky::fakepeer 0.1 [list source [file join $dir fakepeer.tcl]]
package ifneeded tacky::mocksession 0.1 [list source [file join $dir mock_session.tcl]]
package ifneeded tacky::mockmedia 0.1 [list source [file join $dir mock_media.tcl]]
package ifneeded tacky::mediaconformance 0.1 [list source [file join $dir media_conformance.tcl]]
package ifneeded tacky::chaospeer 0.1 [list source [file join $dir chaospeer.tcl]]
package ifneeded tacky::draftsharness 0.1 [list source [file join $dir drafts_harness.tcl]]
package ifneeded tacky::mockstream 0.1 [list source [file join $dir mock_stream.tcl]]
package ifneeded tacky::sessionrig 0.1 [list source [file join $dir session_rig.tcl]]
# Stand-ins for the OMEMO 2 binding and SCE codec until they are merged.
package ifneeded tacky::omemov2standin 0.1 [list source [file join $dir omemo_v2_standin.tcl]]
# A stand-in for tacky::olm (ext/olm, the Matrix crypto binding) until it is merged.
package ifneeded tacky::matrixolmstandin 0.1 [list source [file join $dir matrix_olm_standin.tcl]]
# The Matrix suites' fixture: the fake gateway and the scripted peer.
package ifneeded tacky::matrixfixture 0.1 [list source [file join $dir matrix_fixture.tcl]]
package ifneeded tacky::megolmfixture 0.1 [list source [file join $dir megolm_fixture.tcl]]
# Two accounts with a PEP each, for the OpenPGP suites (openpgp.tcl).
package ifneeded tacky::oxfixture 0.1 [list source [file join $dir ox_fixture.tcl]]
package ifneeded tacky::threeharness 0.1 [list source [file join $dir three_harness.tcl]]
# The Delta Chat suites' fixture: two accounts, their servers and gateways.
package ifneeded tacky::chatmailfixture 0.1 [list source [file join $dir chatmail_fixture.tcl]]
