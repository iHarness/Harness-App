#include <stdint.h>
int32_t orbit_probe(const uint8_t *secret, const uint8_t *peer);
typedef int32_t (*OrbitEvent)(int32_t stage, int32_t percent, const char *path);
typedef int32_t (*OrbitStore)(int32_t action, const char *key, uint8_t *data, int32_t length);
int32_t orbit_install(const char *path, const char *email, const char *password, const char *team,
                      const uint8_t *pair, int32_t length, int32_t remote, const char *ports, const char *icons, const char *tracked,
                      int32_t transport, int32_t spotify, const char *expectedID, const char *verifiedDevice, OrbitEvent event, OrbitStore storage);
int32_t orbit_certificates(const char *email, const char *password, const char *team, const char *serial, OrbitEvent event, OrbitStore storage);
int32_t orbit_key_matches(const uint8_t *key,int32_t k,const uint8_t *cert,int32_t c);
int32_t orbit_discover(uint16_t *ports, int32_t capacity);
int32_t orbit_validate_ipa(const char *path);
int32_t harness_ipa_info(const char *path, uint8_t *output, int32_t capacity);
