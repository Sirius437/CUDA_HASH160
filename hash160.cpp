/*
 * Bitcoin Hash160 (RIPEMD160(SHA256(x))) for Kangacuda
 */

#include "hash160.h"

void Hash160::Compute(const uint8_t* data, size_t len, uint8_t* hash160) {
    uint8_t sha256_hash[32];
    
    // First SHA256
    SHA256::Hash(data, len, sha256_hash);
    
    // Then RIPEMD160
    RIPEMD160::Hash(sha256_hash, 32, hash160);
}

void Hash160::ComputeFromPublicKey(const uint8_t* pubkey, size_t len, uint8_t* hash160) {
    Compute(pubkey, len, hash160);
}
