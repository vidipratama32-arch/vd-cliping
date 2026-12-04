"""Menyesuaikan folder android/ hasil `flutter create`. Jalankan dari akar proyek."""
import pathlib, re

m = pathlib.Path('android/app/src/main/AndroidManifest.xml')
s = m.read_text()
if 'MANAGE_EXTERNAL_STORAGE' not in s:
    perms = '''    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>
    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>
    <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="29"/>
    <application android:requestLegacyExternalStorage="true"'''
    s = s.replace('    <application', perms, 1)
s = s.replace('android:label="vd_cliping"', 'android:label="VD Cliping"')
m.write_text(s)

g = next(p for p in map(pathlib.Path, ['android/app/build.gradle.kts', 'android/app/build.gradle']) if p.exists())
s, n = re.subn(r'(minSdk(?:Version)?\s*=?\s*)flutter\.minSdkVersion', r'\g<1>24', g.read_text())
assert n == 1, 'baris minSdk tidak ditemukan'
g.write_text(s)
print('Android siap.')
