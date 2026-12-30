/*
 * @file        LeftoverCipher.java
 * @description Reads the values that the plain mode of flutter_secure_storage 9.2.4 wrote (AES-CBC under a random key,
 *              the key wrapped with an RSA key of the Android key store) — the app never chose other algorithms. It only
 *              reads: it makes no key and changes no file. Upstream's cipher made new keys when it could not read the
 *              old ones, which ended every value written with them.
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-12-30
 * @lastUpdated 2026-12-30
 *
 * @functions
 *  - LeftoverCipher(context): unwrap the AES key; throws when it cannot
 *  - decrypt(value): the plain bytes of one stored value (16-byte IV, then the ciphertext)
 *
 * Notes:
 *  - KEY_FILE / KEY_NAME / the RSA alias are upstream's names; do not change them.
 */
package com.it_nomads.fluttersecurestorage;

import android.content.Context;
import android.util.Base64;

import java.security.GeneralSecurityException;
import java.security.Key;
import java.security.KeyStore;

import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;

class LeftoverCipher {

    private static final String KEY_FILE = "FlutterSecureKeyStorage";
    private static final String KEY_NAME = "VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK";
    private static final int IV_BYTES = 16;

    private final Key key;

    LeftoverCipher(Context context) throws Exception {
        String wrapped = context.getSharedPreferences(KEY_FILE, Context.MODE_PRIVATE).getString(KEY_NAME, null);
        KeyStore keyStore = KeyStore.getInstance("AndroidKeyStore");
        keyStore.load(null);
        Key rsa = keyStore.getKey(context.getPackageName() + ".FlutterSecureStoragePluginKey", null);
        if (wrapped == null || rsa == null) {
            throw new GeneralSecurityException("the key of the leftover values is not there");
        }
        Cipher unwrap = Cipher.getInstance("RSA/ECB/PKCS1Padding", "AndroidKeyStoreBCWorkaround");
        unwrap.init(Cipher.UNWRAP_MODE, rsa);
        key = unwrap.unwrap(Base64.decode(wrapped, Base64.DEFAULT), "AES", Cipher.SECRET_KEY);
    }

    byte[] decrypt(byte[] value) throws GeneralSecurityException {
        if (value.length <= IV_BYTES) throw new GeneralSecurityException("a leftover value is too short");
        Cipher cipher = Cipher.getInstance("AES/CBC/PKCS7Padding");
        cipher.init(Cipher.DECRYPT_MODE, key, new IvParameterSpec(value, 0, IV_BYTES));
        return cipher.doFinal(value, IV_BYTES, value.length - IV_BYTES);
    }
}
