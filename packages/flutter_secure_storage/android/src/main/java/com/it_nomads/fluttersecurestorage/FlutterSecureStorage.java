/*
 * @file        FlutterSecureStorage.java
 * @description The Android store of flutter_secure_storage 9.2.4 (BSD-3-Clause, see LICENSE), rewritten for SnowChat:
 *              one EncryptedSharedPreferences store that is either open or an error. Upstream answers a failed open by
 *              switching to the plain SharedPreferences file of the same name for the life of the process: every read
 *              is then "not there" and every write replaces the real value at the next healthy start. Here:
 *                - a store that cannot be opened throws, and the next call tries again;
 *                - the master key is made only for a store that holds no keysets yet. Asking the key store whether a
 *                  key exists answers "no" when the key store itself fails, and a key made then replaces the real one;
 *                - a store that can never open again (its master key was replaced or is gone, while the key store works)
 *                  is set aside under a name of its own, never erased, and a new one begins. Upstream makes such
 *                  stores: a key made during a failure replaces the real one. Its fallback then carries the app at
 *                  every start, so the values the user lives with are the leftovers of the next line;
 *                - what a fallback run of upstream left in the plain file is taken over only by an empty store, in one
 *                  commit; a store with values drops it;
 *                - a write or a delete is answered after it is on the disk (commit), and fails when it is not.
 *              The file, the key names and the value format are those of upstream with encryptedSharedPreferences: true.
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-12-30
 * @lastUpdated 2026-12-30
 *
 * @functions
 *  - read(key) / readAll() / containsKey(key): read from the open store
 *  - write(key, value) / delete(key) / deleteAll(): change it, on the disk before they return
 *  - addPrefixToKey(key): the name a key has in the store
 *  - ensureOptions(): take the store name and the key prefix from the options of the call
 *  - openEncrypted(plain): open the encrypted store over the plain file; throws, never replaces a master key
 *  - openOrSetAside(plain): the same, and a new store when the one there can never open again
 *  - neverOpens(failure) / masterKeyGone() / keyStoreWorks(): what that is judged by
 *  - setAside(plain) / asideFiles(): the entries of such a store, moved; the files they were moved to
 *  - readLeftover(value): a value of upstream's fallback, decrypted (LeftoverCipher)
 *
 * Notes:
 *  - options: the "options" map of the current call. encryptedSharedPreferences must be "true"; the plain mode of
 *    upstream writes into the same file and is refused. resetOnError is not read: this store never erases on an error.
 *  - store: the open store, kept for the life of this plugin instance (one per Flutter engine). Its keysets are in
 *    memory then, so later calls do not depend on the key store.
 *  - Not thread safe: every call comes from the plugin's one worker thread.
 */
package com.it_nomads.fluttersecurestorage;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import androidx.annotation.VisibleForTesting;
import androidx.security.crypto.EncryptedSharedPreferences;
import androidx.security.crypto.MasterKey;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import javax.crypto.AEADBadTagException;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

public class FlutterSecureStorage {

    /** Where EncryptedSharedPreferences keeps its two keysets (its private constants), in the same file. */
    static final String KEY_KEYSET = "__androidx_security_crypto_encrypted_prefs_key_keyset__";
    static final String VALUE_KEYSET = "__androidx_security_crypto_encrypted_prefs_value_keyset__";

    /** The names upstream's plain mode notes its algorithms under. */
    private static final String ALGORITHM_PREFIX = "FlutterSecureSAlgorithm";

    /** After the store's name: the file of a store set aside; the time follows. */
    static final String ASIDE = ".aside-";

    private static final String KEY_STORE = "AndroidKeyStore";
    private static final String PROBE_ALIAS = "flutter_secure_storage_probe";

    /** Failed opens in a row, the key store working after each, before a store counts as closed for good. */
    private static final int OPEN_TRIES = 3;

    /** Two engines may open the store at the same moment, each on its own thread. */
    private static final Object OPEN_LOCK = new Object();

    protected String ELEMENT_PREFERENCES_KEY_PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg";
    protected Map<String, Object> options;

    private final Context applicationContext;
    private String storeName = "FlutterSecureStorage";
    private SharedPreferences store;
    private String openStoreName;
    private LeftoverCipher leftoverCipher;

    public FlutterSecureStorage(Context context, Map<String, Object> options) {
        this.options = options;
        applicationContext = context.getApplicationContext();
    }

    public String addPrefixToKey(String key) {
        return ELEMENT_PREFERENCES_KEY_PREFIX + "_" + key;
    }

    public boolean containsKey(String key) throws Exception {
        return open().contains(key);
    }

    public String read(String key) throws Exception {
        return open().getString(key, null);
    }

    public Map<String, String> readAll() throws Exception {
        Map<String, String> all = new HashMap<>();
        for (Map.Entry<String, ?> entry : open().getAll().entrySet()) {
            if (entry.getKey().contains(ELEMENT_PREFERENCES_KEY_PREFIX)) {
                String key = entry.getKey().replaceFirst(ELEMENT_PREFERENCES_KEY_PREFIX + '_', "");
                all.put(key, (String) entry.getValue());
            }
        }
        return all;
    }

    public void write(String key, String value) throws Exception {
        commit(open().edit().putString(key, value));
    }

    public void delete(String key) throws Exception {
        commit(open().edit().remove(key));
    }

    /**
     * Everything but the two keysets, by the names in the file: the encrypted store's own clear() decrypts every entry
     * first, and one that cannot be decrypted would keep all of them.
     */
    public void deleteAll() throws Exception {
        open();
        SharedPreferences plain = applicationContext.getSharedPreferences(storeName, Context.MODE_PRIVATE);
        SharedPreferences.Editor rest = plain.edit();
        for (String key : plain.getAll().keySet()) {
            if (!key.equals(KEY_KEYSET) && !key.equals(VALUE_KEYSET)) rest.remove(key);
        }
        commit(rest);
        for (String name : asideFiles()) {
            if (!applicationContext.deleteSharedPreferences(name)) {
                throw new IOException("a store set aside could not be deleted");
            }
        }
    }

    protected void ensureOptions() {
        Object name = options.get("sharedPreferencesName");
        if (name instanceof String && !((String) name).isEmpty()) storeName = (String) name;
        Object prefix = options.get("preferencesKeyPrefix");
        if (prefix instanceof String && !((String) prefix).isEmpty()) ELEMENT_PREFERENCES_KEY_PREFIX = (String) prefix;
    }

    private static void commit(SharedPreferences.Editor editor) throws IOException {
        if (!editor.commit()) throw new IOException("the secure store could not be written to the disk");
    }

    /** The open store. Throws when it cannot be opened; nothing was changed then, and the next call tries again. */
    private SharedPreferences open() throws Exception {
        ensureOptions();
        if (!"true".equals(options.get("encryptedSharedPreferences"))) {
            throw new IllegalArgumentException("only encryptedSharedPreferences: true is supported");
        }
        if (store != null && storeName.equals(openStoreName)) return store;
        synchronized (OPEN_LOCK) {
            SharedPreferences plain = applicationContext.getSharedPreferences(storeName, Context.MODE_PRIVATE);
            SharedPreferences opened = openOrSetAside(plain);
            settleLeftovers(plain, opened);
            store = opened;
            openStoreName = storeName;
            return opened;
        }
    }

    /** Opens the store. One that can never open again is set aside for a new, empty one; any other failure is thrown. */
    private SharedPreferences openOrSetAside(SharedPreferences plain) throws Exception {
        for (int tries = 1; ; tries++) {
            try {
                return openEncrypted(plain);
            } catch (Exception e) {
                if (!plain.contains(KEY_KEYSET) || !plain.contains(VALUE_KEYSET) || !neverOpens(e)) throw e;
                if (tries == OPEN_TRIES) break;
            }
        }
        setAside(plain);
        return openEncrypted(plain);
    }

    /**
     * Whether [failure] says that the keysets were sealed with another key than the one there is now. A key store that
     * fails for a moment never says so: decryption with a wrong key, or a key it answers it does not have, does. It has
     * to work right afterwards, too.
     */
    private boolean neverOpens(Exception failure) {
        boolean wrongKey = false;
        for (Throwable t = failure; t != null && !wrongKey; t = t.getCause()) wrongKey = t instanceof AEADBadTagException;
        return (wrongKey || masterKeyGone()) && keyStoreWorks();
    }

    /** The key store answers that it has no master key. (getKey throws when it fails; containsAlias would say no.) */
    @VisibleForTesting
    protected boolean masterKeyGone() {
        try {
            KeyStore keys = KeyStore.getInstance(KEY_STORE);
            keys.load(null);
            return keys.getKey(MasterKey.DEFAULT_MASTER_KEY_ALIAS, null) == null;
        } catch (Exception e) {
            return false;
        }
    }

    /** Makes a key, seals and opens something with it, and deletes it. */
    @VisibleForTesting
    protected boolean keyStoreWorks() {
        try {
            KeyGenerator maker = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEY_STORE);
            maker.init(new KeyGenParameterSpec
                    .Builder(PROBE_ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setKeySize(256)
                    .build());
            SecretKey key = maker.generateKey();
            byte[] text = "probe".getBytes(StandardCharsets.UTF_8);
            Cipher seal = Cipher.getInstance("AES/GCM/NoPadding");
            seal.init(Cipher.ENCRYPT_MODE, key);
            byte[] sealed = seal.doFinal(text);
            Cipher open = Cipher.getInstance("AES/GCM/NoPadding");
            open.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, seal.getIV()));
            boolean works = Arrays.equals(text, open.doFinal(sealed));
            KeyStore keys = KeyStore.getInstance(KEY_STORE);
            keys.load(null);
            keys.deleteEntry(PROBE_ALIAS);
            return works;
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * Moves the entries of a store that never opens again, its keysets with them, into a file of their own. The copy is
     * on the disk before anything goes; what upstream's fallback wrote stays where it is.
     */
    private void setAside(SharedPreferences plain) throws IOException {
        SharedPreferences.Editor kept = applicationContext
                .getSharedPreferences(storeName + ASIDE + System.currentTimeMillis(), Context.MODE_PRIVATE).edit();
        SharedPreferences.Editor rest = plain.edit();
        for (Map.Entry<String, ?> entry : plain.getAll().entrySet()) {
            String key = entry.getKey();
            if (key.contains(ELEMENT_PREFERENCES_KEY_PREFIX) || key.startsWith(ALGORITHM_PREFIX)) continue;
            if (entry.getValue() instanceof String) kept.putString(key, (String) entry.getValue());
            rest.remove(key);
        }
        commit(kept);
        commit(rest);
    }

    /** The names of the stores set aside. */
    private List<String> asideFiles() {
        List<String> names = new ArrayList<>();
        String[] files = new File(applicationContext.getApplicationInfo().dataDir, "shared_prefs").list();
        if (files == null) return names;
        for (String file : files) {
            if (file.startsWith(storeName + ASIDE) && file.endsWith(".xml")) {
                names.add(file.substring(0, file.length() - ".xml".length()));
            }
        }
        return names;
    }

    /**
     * Opens the encrypted store that lies over [plain]. With both keysets there, only the key they were sealed with
     * can open them: it is named, never made — a missing or failing key is an error.
     */
    @VisibleForTesting
    @SuppressWarnings("deprecation") // the overload with an alias is the one that does not make a key
    protected SharedPreferences openEncrypted(SharedPreferences plain) throws GeneralSecurityException, IOException {
        String alias = MasterKey.DEFAULT_MASTER_KEY_ALIAS;
        if (!plain.contains(KEY_KEYSET) || !plain.contains(VALUE_KEYSET)) {
            new MasterKey.Builder(applicationContext)
                    .setKeyGenParameterSpec(new KeyGenParameterSpec
                            .Builder(alias, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                            .setKeySize(256)
                            .build())
                    .build();
        }
        return EncryptedSharedPreferences.create(
                storeName,
                alias,
                applicationContext,
                EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        );
    }

    /** A value upstream's plain mode wrote, decrypted. */
    @VisibleForTesting
    protected String readLeftover(String value) throws Exception {
        if (leftoverCipher == null) leftoverCipher = new LeftoverCipher(applicationContext);
        return new String(leftoverCipher.decrypt(Base64.decode(value, Base64.DEFAULT)), StandardCharsets.UTF_8);
    }

    /**
     * What a fallback run of upstream left in the plain file. Such a run saw an empty store, so what it wrote never
     * replaces a value of this one: only a store that holds nothing takes it over, all of it in one commit.
     */
    private void settleLeftovers(SharedPreferences plain, SharedPreferences opened) throws Exception {
        Map<String, String> left = new HashMap<>();
        boolean holdsValues = false;
        for (Map.Entry<String, ?> entry : plain.getAll().entrySet()) {
            String key = entry.getKey();
            if (key.contains(ELEMENT_PREFERENCES_KEY_PREFIX)) {
                if (entry.getValue() instanceof String) left.put(key, (String) entry.getValue());
            } else if (!key.equals(KEY_KEYSET) && !key.equals(VALUE_KEYSET) && !key.startsWith(ALGORITHM_PREFIX)) {
                holdsValues = true; // an entry of the encrypted store: its name is encrypted too
            }
        }
        if (left.isEmpty()) return;
        if (!holdsValues) {
            SharedPreferences.Editor taken = opened.edit();
            for (Map.Entry<String, String> entry : left.entrySet()) {
                taken.putString(entry.getKey(), readLeftover(entry.getValue()));
            }
            commit(taken);
        }
        SharedPreferences.Editor rest = plain.edit();
        for (String key : left.keySet()) rest.remove(key);
        rest.remove(ALGORITHM_PREFIX + "Key");
        rest.remove(ALGORITHM_PREFIX + "Storage");
        commit(rest);
    }
}
