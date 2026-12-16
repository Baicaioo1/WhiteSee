import os, pathlib, plistlib, shutil, subprocess, tempfile, zipfile
P=pathlib.Path
helper=P(__file__).resolve().parent/'Installer/migrate.zsh'
with tempfile.TemporaryDirectory(prefix='ws-upgrade-check-') as tmp:
    t=P(tmp); sysapps=t/'Applications'; user=t/'account'; apps=user/'Applications'; desktop=user/'Desktop'
    for directory in (sysapps,apps,desktop): directory.mkdir(parents=True)
    canonical=sysapps/'WhiteSee.app'; old=apps/'WhiteSee.app'; legacy=sysapps/'映览.app'
    linked=desktop/'WhiteSee.app'; other=apps/'WhiteSee Other.app'
    (canonical/'Contents/MacOS').mkdir(parents=True)
    info=dict(CFBundleName='WhiteSee upgrade fixture',CFBundleIdentifier='local.baicai.yinglan',CFBundleVersion='17',CFBundleExecutable='WhiteSee',CFBundlePackageType='APPL')
    (canonical/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    shutil.copy('/usr/bin/true',canonical/'Contents/MacOS/WhiteSee')
    subprocess.run(['/usr/bin/codesign','--force','--sign','-',str(canonical)],check=True)

    for p in (old,legacy,other): shutil.copytree(canonical,p)
    (other/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(info,CFBundleIdentifier='example.unrelated')))
    linked.symlink_to(old)
    def run(phase, ok=True):
        result=subprocess.run(['/bin/zsh','-f',str(helper),phase,str(sysapps),str(user),info['CFBundleVersion']],capture_output=True,text=True)
        assert (result.returncode==0)==ok,(result.returncode,result.stdout,result.stderr)
        return result
    with (old/'Contents/MacOS/WhiteSee').open('rb') as held:
        assert '请先退出' in run('preinstall',False).stderr
    print('PASS running copy blocks migration',flush=True)
    run('preinstall')
    assert old.is_dir() and legacy.is_dir() and not (user/'Library').exists()
    print('PASS preinstall preserves all prior copies',flush=True)
    run('postinstall')
    assert canonical.is_dir() and not old.exists() and not legacy.exists() and other.exists()
    assert linked.is_symlink() and linked.resolve()==canonical.resolve()
    archives=list((user/'Library').rglob('*.zip'))
    assert len(archives)==2
    for a in archives:
        with zipfile.ZipFile(a) as z: assert z.testzip() is None
    print('PASS personal and legacy copies archived, unrelated app preserved, desktop follows canonical app',flush=True)
    run('postinstall')
    assert len(list((user/'Library').rglob('*.zip')))==2
    print('PASS same version reinstall creates no additional backup or live copy',flush=True)
    shutil.copytree(canonical,old)
    (old/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(info,CFBundleVersion='999')))
    assert '较新' in run('preinstall',False).stderr and old.exists()
    print('PASS newer version preserved',flush=True)
