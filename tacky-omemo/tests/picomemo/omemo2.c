/* Not picomemo's: omemo.c compiled a second time as OMEMO 2 (its
 * `#ifdef OMEMO2` code), every exported name prefixed omemo2 so that this
 * build and the OMEMO 0.3 one link into one test binary. The driver
 * (driver.h, the omemoDriver* functions) is shared, as is hacl.c. Its sizes
 * for the OMEMO 2 half of tests/interop.rs, as shim.c gives the
 * other build's. */
#define OMEMO2
#define omemoLoadMessageKey           omemo2LoadMessageKey
#define omemoStoreMessageKey          omemo2StoreMessageKey
#define omemoRandom                   omemo2Random
#define omemoSetCallbacks             omemo2SetCallbacks
#define omemoSerializeKey             omemo2SerializeKey
#define omemoSetupStore               omemo2SetupStore
#define omemoRefillPreKeys            omemo2RefillPreKeys
#define omemoRotateSignedPreKey       omemo2RotateSignedPreKey
#define omemoGetSerializedStoreSize   omemo2GetSerializedStoreSize
#define omemoSerializeStore           omemo2SerializeStore
#define omemoDeserializeStore         omemo2DeserializeStore
#define omemoGetSerializedSessionSize omemo2GetSerializedSessionSize
#define omemoSerializeSession         omemo2SerializeSession
#define omemoDeserializeSession       omemo2DeserializeSession
#define omemoInitiateSession          omemo2InitiateSession
#define omemoEncryptKey               omemo2EncryptKey
#define omemoDecryptKey               omemo2DecryptKey
#define omemoHeartbeat                omemo2Heartbeat
#define omemoEncryptMessage           omemo2EncryptMessage
#define omemoDecryptMessage           omemo2DecryptMessage
#include "omemo.c"

const size_t picomemo2Sizes[3] = {
    sizeof(struct omemoStore),
    sizeof(struct omemoSession),
    sizeof(struct omemoKeyMessage),
};
