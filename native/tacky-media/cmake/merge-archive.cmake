# cmake -DOUT=libanother_rtc.a -DLIST=<file> -DAR=<ar> [-DAPPLE=1] -P merge-archive.cmake
#
# One static archive out of the objects and archives LIST names, one per
# line: GNU ar's MRI script (ADDMOD an object, ADDLIB an archive's every
# member), or Apple's libtool -static, which takes both alike.
file(STRINGS "${LIST}" _items)
file(REMOVE "${OUT}")
if(APPLE)
  execute_process(COMMAND libtool -static -o "${OUT}" ${_items} RESULT_VARIABLE _rc)
else()
  set(_mri "CREATE ${OUT}\n")
  foreach(_i IN LISTS _items)
    if(_i MATCHES "\\.a$")
      string(APPEND _mri "ADDLIB ${_i}\n")
    else()
      string(APPEND _mri "ADDMOD ${_i}\n")
    endif()
  endforeach()
  string(APPEND _mri "SAVE\nEND\n")
  file(WRITE "${OUT}.mri" "${_mri}")
  execute_process(COMMAND "${AR}" -M INPUT_FILE "${OUT}.mri" RESULT_VARIABLE _rc)
endif()
if(NOT _rc EQUAL 0)
  file(REMOVE "${OUT}")
  message(FATAL_ERROR "merging ${OUT} failed: ${_rc}")
endif()
