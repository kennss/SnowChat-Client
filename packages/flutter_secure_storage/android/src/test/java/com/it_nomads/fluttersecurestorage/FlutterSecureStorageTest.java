/*
 * @file        FlutterSecureStorageTest.java
 * @description A store sealed with a key that is lost is set aside, and only such a one. The store is open or an error: a failed open answers nothing, writes nothing and is tried again; what
 *              upstream's fallback left never replaces a value; a write that did not reach the disk is a failure.
 *              The JVM has no Android key store, so the encrypted store is a stand-in over the same file.
 * @author      Kennt Kim
 * @company     Calida Lab
 * @created     2026-12-30
 * @lastUpdated 2026-12-30
 *
 * @functions
 *  - Store: the store under test — failing opens, the stand-in and the leftover cipher are set by the test
 *  - Sealed: a stand-in for EncryptedSharedPreferences: names and values are kept under other names in the same file
 *
 * Run: cd app/android && ./gradlew :flutter_secure_storage:testDebugUnitTest
 */
package com.it_nomads.fluttersecurestorage;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import android.content.Context;
import android.content.SharedPreferences;

import androidx.test.core.app.ApplicationProvider;

import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

import java.io.File;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.security.KeyStoreException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

import javax.crypto.AEADBadTagException;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 34)
public class FlutterSecureStorageTest {

    private Context context;
    private SharedPreferences plain;

    @Before
    public void setUp() {
        context = ApplicationProvider.getApplicationContext();
        plain = context.getSharedPreferences("FlutterSecureStorage", Context.MODE_PRIVATE);
    }

    private Store store() {
        Map<String, Object> options = new HashMap<>();
        options.put("encryptedSharedPreferences", "true");
        return new Store(context, options);
    }

    private Map<String, Object> onDisk() {
        return new HashMap<>(plain.getAll());
    }

    @Test
    public void failedOpenIsAnErrorForEveryCallAndChangesNothing() throws Exception {
        Store healthy = store();
        healthy.write(healthy.addPrefixToKey("snow_id"), "mine");
        Map<String, Object> before = onDisk();

        Store failing = store();
        failing.openFails = true;
        String key = failing.addPrefixToKey("snow_id");
        assertThrows(KeyStoreException.class, () -> failing.read(key));
        assertThrows(KeyStoreException.class, () -> failing.containsKey(key));
        assertThrows(KeyStoreException.class, failing::readAll);
        assertThrows(KeyStoreException.class, () -> failing.write(key, "another"));
        assertThrows(KeyStoreException.class, () -> failing.delete(key));
        assertThrows(KeyStoreException.class, failing::deleteAll);
        assertEquals(before, onDisk());

        // The same instance, as soon as the key store answers again.
        failing.openFails = false;
        assertEquals("mine", failing.read(key));
    }

    @Test
    public void openStoreDoesNotAskTheKeyStoreAgain() throws Exception {
        Store store = store();
        store.write(store.addPrefixToKey("a"), "1");
        store.openFails = true;
        assertEquals("1", store.read(store.addPrefixToKey("a")));
        assertEquals(1, store.opens);
    }

    @Test
    public void leftoversNeverReplaceValues() throws Exception {
        Store store = store();
        String id = store.addPrefixToKey("snow_id");
        store.write(id, "mine");
        // A fallback run of upstream: a sign-up on a store that looked empty.
        plain.edit().putString(id, "left:other").putString(store.addPrefixToKey("new"), "left:x")
                .putString("FlutterSecureSAlgorithmKey", "RSA_ECB_PKCS1Padding").commit();

        Store next = store();
        assertEquals("mine", next.read(id));
        assertFalse(next.containsKey(next.addPrefixToKey("new")));
        assertFalse(plain.contains(id));
        assertFalse(plain.contains("FlutterSecureSAlgorithmKey"));
    }

    @Test
    public void emptyStoreTakesTheLeftoversOver() throws Exception {
        Store store = store();
        String id = store.addPrefixToKey("snow_id");
        plain.edit().putString(id, "left:mine").putString(store.addPrefixToKey("b"), "left:2").commit();
        assertEquals("mine", store.read(id));
        Map<String, String> all = store.readAll();
        assertEquals(2, all.size());
        assertEquals("2", all.get("b"));
        assertFalse(plain.contains(id));
    }

    @Test
    public void leftoversThatCannotBeReadStayAndTheOpenFails() {
        Store store = store();
        String id = store.addPrefixToKey("snow_id");
        plain.edit().putString(id, "left:mine").commit();
        store.leftoverFails = true;
        assertThrows(KeyStoreException.class, () -> store.read(id));
        assertTrue(plain.contains(id));
    }

    @Test
    public void writeThatDidNotReachTheDiskIsAFailure() throws Exception {
        Store store = store();
        store.read(store.addPrefixToKey("a"));
        store.sealed.diskFails = true;
        assertThrows(IOException.class, () -> store.write(store.addPrefixToKey("a"), "1"));
        assertThrows(IOException.class, () -> store.delete(store.addPrefixToKey("a")));
    }

    private Set<String> asideFiles() {
        Set<String> names = new HashSet<>();
        String[] files = new File(context.getApplicationInfo().dataDir, "shared_prefs").list();
        if (files != null) for (String f : files) if (f.contains(FlutterSecureStorage.ASIDE)) names.add(f);
        return names;
    }

    @Test
    public void storeSealedWithALostKeyIsSetAsideAndTheFallbacksValuesGoOn() throws Exception {
        Store first = store();
        first.write(first.addPrefixToKey("snow_id"), "of the lost key");
        Map<String, Object> lost = onDisk();
        // Build 1032 on such a phone: every start ran on the fallback, and the account in use is there.
        String id = first.addPrefixToKey("snow_id");
        plain.edit().putString(id, "left:mine").putString("FlutterSecureSAlgorithmKey", "x").commit();

        Store next = store();
        next.wrongKeyOpens = 3;
        assertEquals("mine", next.read(id));
        assertEquals(1, asideFiles().size());
        String aside = asideFiles().iterator().next();
        assertEquals(lost, context.getSharedPreferences(aside.substring(0, aside.length() - 4), Context.MODE_PRIVATE).getAll());

        Store later = store();
        assertEquals("mine", later.read(id));
        assertEquals(1, asideFiles().size());
        later.deleteAll();
        assertTrue(asideFiles().isEmpty());
    }

    @Test
    public void storeWithoutItsMasterKeyIsSetAside() throws Exception {
        Store first = store();
        first.write(first.addPrefixToKey("a"), "1");
        Store next = store();
        next.keyGone = true;
        assertNull(next.read(next.addPrefixToKey("a")));
        assertEquals(1, asideFiles().size());
    }

    @Test
    public void nothingIsSetAsideWhileTheKeyStoreMayAnswerLater() throws Exception {
        Store healthy = store();
        String key = healthy.addPrefixToKey("a");
        healthy.write(key, "1");
        Map<String, Object> before = onDisk();

        Store failing = store();
        failing.openFails = true; // no word of a wrong key
        for (int i = 0; i < 10; i++) assertThrows(KeyStoreException.class, () -> failing.read(key));

        Store broken = store();
        broken.wrongKeyOpens = 100; // a wrong key, from a key store that does not work
        broken.works = false;
        for (int i = 0; i < 10; i++) assertThrows(AEADBadTagException.class, () -> broken.read(key));

        Store once = store();
        once.wrongKeyOpens = 2;
        assertEquals("1", once.read(key));

        assertEquals(before, onDisk());
        assertTrue(asideFiles().isEmpty());
    }

    @Test
    public void deleteAllDoesNotStopAtAnEntryThatCannotBeDecrypted() throws Exception {
        Store store = store();
        store.write(store.addPrefixToKey("a"), "1");
        store.write(store.addPrefixToKey("b"), "2");
        store.sealed.entryBroken = true;
        assertThrows(SecurityException.class, store::readAll);
        store.deleteAll();
        assertEquals(new HashSet<>(Arrays.asList(FlutterSecureStorage.KEY_KEYSET, FlutterSecureStorage.VALUE_KEYSET)),
                onDisk().keySet());
        store.write(store.addPrefixToKey("a"), "3");
        assertEquals("3", store.read(store.addPrefixToKey("a")));
    }

    @Test
    public void plainModeIsRefused() {
        Store store = new Store(context, new HashMap<>());
        assertThrows(IllegalArgumentException.class, () -> store.read(store.addPrefixToKey("a")));
        assertThrows(IllegalArgumentException.class, () -> store.write(store.addPrefixToKey("a"), "1"));
        assertTrue(onDisk().isEmpty());
    }

    @Test
    public void absentIsNull() throws Exception {
        Store store = store();
        assertNull(store.read(store.addPrefixToKey("nothing")));
        assertTrue(store.readAll().isEmpty());
    }

    static class Store extends FlutterSecureStorage {
        boolean openFails;
        boolean leftoverFails;
        /** So many opens fail as with another key than the keysets were sealed with. */
        int wrongKeyOpens;
        /** The key store has no master key: a store with keysets does not open. */
        boolean keyGone;
        boolean works = true;
        int opens;
        Sealed sealed;

        Store(Context context, Map<String, Object> options) {
            super(context, options);
        }

        @Override
        protected SharedPreferences openEncrypted(SharedPreferences plain)
                throws GeneralSecurityException {
            if (openFails) throw new KeyStoreException("the key store does not answer");
            if (wrongKeyOpens > 0) {
                wrongKeyOpens--;
                throw new AEADBadTagException();
            }
            if (keyGone && plain.contains(KEY_KEYSET)) throw new InvalidKeyException("cannot load the key");
            opens++;
            plain.edit().putString(KEY_KEYSET, "k").putString(VALUE_KEYSET, "v").commit();
            sealed = new Sealed(plain);
            return sealed;
        }

        @Override
        protected boolean masterKeyGone() {
            return keyGone;
        }

        @Override
        protected boolean keyStoreWorks() {
            return works;
        }

        @Override
        protected String readLeftover(String value) throws KeyStoreException {
            if (leftoverFails) throw new KeyStoreException("the key store does not answer");
            return value.substring("left:".length());
        }
    }

    /** Names are reversed on the disk, so that they do not contain the prefix, as encrypted names do not. */
    static class Sealed implements SharedPreferences {
        private final SharedPreferences file;
        boolean diskFails;
        /** One entry does not decrypt: reading them all fails, and so does clear(), which reads them all. */
        boolean entryBroken;

        Sealed(SharedPreferences file) {
            this.file = file;
        }

        static String name(String key) {
            return new StringBuilder(key).reverse().toString();
        }

        @Override
        public Map<String, ?> getAll() {
            if (entryBroken) throw new SecurityException("could not decrypt value");
            Map<String, Object> all = new HashMap<>();
            for (Map.Entry<String, ?> e : file.getAll().entrySet()) {
                if (e.getKey().startsWith("__androidx")) continue;
                all.put(name(e.getKey()), e.getValue());
            }
            return all;
        }

        @Override
        public String getString(String key, String absent) {
            return file.getString(name(key), absent);
        }

        @Override
        public boolean contains(String key) {
            return file.contains(name(key));
        }

        @Override
        public Editor edit() {
            Editor to = file.edit();
            Set<String> known = new HashSet<>(file.getAll().keySet());
            return new Editor() {
                @Override
                public Editor putString(String key, String value) {
                    to.putString(name(key), value);
                    return this;
                }

                @Override
                public Editor remove(String key) {
                    to.remove(name(key));
                    return this;
                }

                @Override
                public Editor clear() {
                    getAll();
                    for (String k : known) if (!k.startsWith("__androidx")) to.remove(k);
                    return this;
                }

                @Override
                public boolean commit() {
                    return !diskFails && to.commit();
                }

                @Override
                public void apply() {
                    throw new AssertionError("a write must be answered from the disk");
                }

                @Override
                public Editor putStringSet(String key, Set<String> values) {
                    throw new UnsupportedOperationException();
                }

                @Override
                public Editor putInt(String key, int value) {
                    throw new UnsupportedOperationException();
                }

                @Override
                public Editor putLong(String key, long value) {
                    throw new UnsupportedOperationException();
                }

                @Override
                public Editor putFloat(String key, float value) {
                    throw new UnsupportedOperationException();
                }

                @Override
                public Editor putBoolean(String key, boolean value) {
                    throw new UnsupportedOperationException();
                }
            };
        }

        @Override
        public Set<String> getStringSet(String key, Set<String> absent) {
            throw new UnsupportedOperationException();
        }

        @Override
        public int getInt(String key, int absent) {
            throw new UnsupportedOperationException();
        }

        @Override
        public long getLong(String key, long absent) {
            throw new UnsupportedOperationException();
        }

        @Override
        public float getFloat(String key, float absent) {
            throw new UnsupportedOperationException();
        }

        @Override
        public boolean getBoolean(String key, boolean absent) {
            throw new UnsupportedOperationException();
        }

        @Override
        public void registerOnSharedPreferenceChangeListener(OnSharedPreferenceChangeListener listener) {
        }

        @Override
        public void unregisterOnSharedPreferenceChangeListener(OnSharedPreferenceChangeListener listener) {
        }
    }
}
