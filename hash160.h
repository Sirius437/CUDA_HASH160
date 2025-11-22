/*
 * Bitcoin Hash160 (RIPEMD160(SHA256(x))) for Kangacuda
 */

#ifndef HASH160_H
#define HASH160_H

#include "sha256.h"
#include "ripemd160.h"

class Hash160 {
public:
    // Compute Hash160 = RIPEMD160(SHA256(data))
    static void Compute(const uint8_t* data, size_t len, uint8_t* hash160);
    
    // Compute Hash160 from a public key (33 or 65 bytes)
    static void ComputeFromPublicKey(const uint8_t* pubkey, size_t len, uint8_t* hash160);
};

#endif // HASH160_H
