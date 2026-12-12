import React, { useEffect, useState, useCallback } from 'react'

const fmt = (iso) => (iso ? new Date(iso).toLocaleString('de-DE') : 'nie')

function CopyField({ label, url }) {
  const [copied, setCopied] = useState(false)
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(url)
      setCopied(true); setTimeout(() => setCopied(false), 1500)
    } catch { /* clipboard nicht verfuegbar */ }
  }
  return (
    <div className="copyrow">
      <div className="copylabel">{label}</div>
      <code className="copyurl">{url}</code>
      <button className="btn small ghost" onClick={copy}>{copied ? '✓ Kopiert' : 'Kopieren'}</button>
    </div>
  )
}

export default function App() {
  const [status, setStatus] = useState(null)
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState(null)
  const [base, setBase] = useState('')
  const [pbUsername, setPbUsername] = useState('')
  const [pbPassword, setPbPassword] = useState('')
  const [pbToken, setPbToken] = useState('')

  useEffect(() => { setBase(window.location.origin) }, [])

  const load = useCallback(async () => {
    try {
      const r = await fetch('/api/status')
      if (!r.ok) throw new Error(`HTTP ${r.status}: ${await r.text()}`)
      setStatus(await r.json())
    } catch (e) {
      setMsg(`Status-Fehler: ${e.message}`)
    }
  }, [])

  useEffect(() => {
    load()
    const t = setInterval(load, 30000)
    return () => clearInterval(t)
  }, [load])

  const refresh = async () => {
    setBusy(true); setMsg(null)
    try {
      const r = await fetch('/api/refresh', { method: 'POST' })
      const data = await r.json()
      if (!r.ok) throw new Error(data.error || `HTTP ${r.status}`)
      setStatus((s) => ({ ...(s || {}), ...data }))
      setMsg(`✅ Sync OK: ${data.numbers} Nummern`)
    } catch (e) {
      setMsg(`❌ Refresh fehlgeschlagen: ${e.message}`)
    } finally { setBusy(false) }
  }

  const savePhoneblock = async () => {
    setBusy(true); setMsg(null)
    try {
      const r = await fetch('/api/phoneblock', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ username: pbUsername, password: pbPassword, token: pbToken }),
      })
      const data = await r.json()
      if (!r.ok) throw new Error(data.error || `HTTP ${r.status}`)
      setPbPassword(''); setPbToken('')
      if (data.saved) {
        // Gespeichert, aber der sofortige Sync danach ist fehlgeschlagen
        setMsg(`⚠️ Gespeichert, aber Sync meldete: ${data.error || 'unbekannter Fehler'}`)
        load()
        return
      }
      const pbTxt = data.phoneblock?.ok
        ? `PhoneBlock: ${data.phoneblock.count} Nummern importiert`
        : data.phoneblock?.error ? `PhoneBlock-Fehler: ${data.phoneblock.error}` : ''
      setMsg(`✅ Gespeichert + synchronisiert: ${data.numbers} Nummern gesamt.${pbTxt ? ' ' + pbTxt : ''}`)
      load()
    } catch (e) {
      setMsg(`❌ PhoneBlock: ${e.message}`)
    } finally { setBusy(false) }
  }

  const removePhoneblock = async () => {
    setBusy(true); setMsg(null)
    try {
      const r = await fetch('/api/phoneblock', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ username: '', password: '', token: '' }),
      })
      const data = await r.json()
      if (!r.ok) throw new Error(data.error || `HTTP ${r.status}`)
      setMsg('✅ PhoneBlock-Zugang entfernt.')
      load()
    } catch (e) {
      setMsg(`❌ ${e.message}`)
    } finally { setBusy(false) }
  }

  if (!status) return <div className="wrap"><div className="card">Lade …</div></div>

  const formats = [
    { name: 'TXT', desc: 'Textliste', path: '/blocklist.txt' },
    { name: 'FRITZ-XML', desc: 'FRITZ!Box-Telefonbuch', path: '/blocklist.xml' },
    { name: 'vCard', desc: 'Handy-Kontakte', path: '/blocklist.vcf' },
    { name: 'Top-CSV', desc: 'wahrscheinlichster Spam', path: '/blocklist.top.csv' },
    { name: 'CSV', desc: 'Tabellen', path: '/blocklist.csv' },
    { name: 'JSON', desc: 'Automatisierung', path: '/blocklist.json' },
  ]

  return (
    <div className="wrap">
      <header>
        <h1>🛡️ RufBlocker</h1>
        <p>Spam-Anruf-Blocklisten für FRITZ!Box &amp; alle Geräte</p>
      </header>

      <section className="grid">
        <div className="card stat">
          <h3>Geblockte Nummern</h3>
          <p className="big">{status.numbers?.toLocaleString('de-DE') ?? '–'}</p>
        </div>
        <div className="card stat">
          <h3>Letzter Sync</h3>
          <p className="big">{fmt(status.last_sync)}</p>
          <p className="dim">automatisch alle {Math.round((status.interval_s || 0) / 3600)} h</p>
        </div>
        <div className={`card stat ${status.ok ? 'ok' : 'warn'}`}>
          <h3>Quellen</h3>
          <p className="big">{status.ok ? '✅ OK' : `⚠️ ${status.errors?.length ?? 0} Fehler`}</p>
          <p className="dim">{status.sources?.length ?? 0} konfiguriert</p>
        </div>
        <div className="card stat">
          <h3>FRITZ!Boxen</h3>
          <p className="big">{status.boxes_configured}</p>
          <p className="dim">TR-064-Push</p>
        </div>
      </section>

      {status.hint && (
        <section className="card hint">
          <h3>ℹ️ Hinweis zum Sync</h3>
          <p>{status.hint}</p>
          <p className="dim">Quellen im Container: <code>pct exec &lt;CTID&gt; -- nano /etc/rufblocker/sources.txt</code></p>
        </section>
      )}

      {status.kept_old_list && (
        <section className="card warn">
          <h3>⚠️ Letzter Sync brachte 0 Nummern</h3>
          <p>Alle Quellen waren fehlerhaft – die bestehende Liste wurde behalten, nicht geleert.</p>
        </section>
      )}

      <section className="card">
        <h3>Aktionen</h3>
        <button className="btn primary" onClick={refresh} disabled={busy}>
          {busy ? '⏳ Sync läuft …' : '🔄 Jetzt synchronisieren'}
        </button>
        {msg && <p className="msg">{msg}</p>}
      </section>

      <section className="card">
        <h3>📇 PhoneBlock verbinden (empfohlen!)</h3>
        <p className="dim">
          PhoneBlock ist die <strong>gepflegte deutsche Community-Liste</strong> (täglich aktualisiert).
          RufBlocker importiert deine persönlichen Blocklisten-Einträge automatisch bei jedem Sync –
          die Nummern landen in <strong>allen</strong> Ausgaben (XML, TXT, vCard, TR-064-Push).
        </p>
        {status.phoneblock_configured ? (
          <>
            {status.phoneblock?.ok ? (
              <p className="ok">✅ Verbunden – letzter Import: {status.phoneblock.count} Nummern</p>
            ) : (
              <p className="errtext">⚠️ Verbunden, aber letzter Import fehlgeschlagen:<br />
                <code>{status.phoneblock?.error || 'unbekannter Fehler'}</code></p>
            )}
            <p className="dim">
              {status.phoneblock?.ok
                ? 'Die Nummern werden bei jedem Sync automatisch aktualisiert.'
                : 'Häufigste Ursachen: 404 = RufBlocker im CT ist veraltet (Installer erneut ausführen) · 401 = Benutzername/Passwort falsch.'}
            </p>
            <button className="btn small ghost" onClick={removePhoneblock} disabled={busy}>
              Verbindung trennen
            </button>
          </>
        ) : (
          <>
            <ol className="dim">
              <li>Kostenloses Konto erstellen: <a href="https://phoneblock.net/phoneblock" target="_blank" rel="noreferrer">phoneblock.net</a> → „Registrieren“</li>
              <li>Die Willkommens-Mail enthält <strong>Benutzername (UUID)</strong> und <strong>Passwort</strong> – beides hier eintragen</li>
              <li>Optional in der PhoneBlock-App Spam-Nummern melden, damit die Community-Liste wächst</li>
            </ol>
            <div className="form">
              <label>Benutzername (UUID aus der Willkommens-Mail)
                <input type="text" value={pbUsername} onChange={(e) => setPbUsername(e.target.value)}
                       placeholder="daa3a2f4-2066-4916-…" autoComplete="username" />
              </label>
              <label>Passwort
                <input type="password" value={pbPassword} onChange={(e) => setPbPassword(e.target.value)}
                       placeholder="PhoneBlock-Passwort" autoComplete="current-password" />
              </label>
              <p className="dim">Alternative: Statt Benutzername/Passwort kannst du einen <strong>Token</strong> eintragen
                (aus deinem PhoneBlock-Konto bzw. dem persönlichen Link, sofern du einen hast):</p>
              <label>Token (optional)
                <input type="text" value={pbToken} onChange={(e) => setPbToken(e.target.value)}
                       placeholder="nur falls vorhanden" />
              </label>
              <button className="btn primary" onClick={savePhoneblock} disabled={busy}>
                {busy ? '⏳ Speichere …' : '💾 Verbinden & synchronisieren'}
              </button>
              <p className="dim">Die Zugangsdaten werden nur im Container gespeichert
                (<code>/etc/rufblocker/phoneblock.json</code>, nur root lesbar) und
                verschlüsselt übertragen – nirgends sonst.</p>
            </div>
          </>
        )}
        {status.phoneblock_hint && <p className="dim">{status.phoneblock_hint}</p>}
      </section>

      <section className="card">
        <h3>📋 Liste abrufen (Formate)</h3>
        <div className="formats">
          {formats.map((f) => (
            <a key={f.path} className="format" href={f.path} target="_blank" rel="noreferrer">
              <strong>{f.name}</strong>
              <span>{f.desc}</span>
            </a>
          ))}
        </div>
      </section>

      <section className="card">
        <h3>🟦 In der FRITZ!Box einbinden</h3>
        <p className="dim">Telefonie → Telefonbuch → Neues Telefonbuch → „Telefonbuch eines Online-Anbieters nutzen“, URL eintragen:</p>
        <CopyField label="Telefonbuch-URL" url={`${base}/blocklist.xml`} />
        <p className="dim" style={{ marginTop: 12 }}>Oder automatisch per TR-064: <code>/etc/rufblocker/boxes.json</code> im Container ausfüllen.</p>
      </section>

      <section className="card">
        <h3>📱 Auf Handy / Tablet (z. B. Speedport-Nutzer)</h3>
        <p className="dim">vCard öffnen oder importieren:</p>
        <CopyField label="vCard-URL" url={`${base}/blocklist.vcf`} />
      </section>

      <section className="card">
        <h3>📡 Speedport, UniFi &amp; Provider-Router</h3>
        <p className="dim">
          Diese Router können <strong>keine</strong> Online-Listen abonnieren – bei Speedport &amp; Co. ist das eine
          Firmware-Grenze, UniFi-Gateways haben gar keine Telefonie-Funktion. Was praktikabel ist:
        </p>
        <ul className="dim">
          <li><strong>Manuelle Rufsperren (wenige Plätze):</strong> <code>Top-Liste</code> als CSV öffnen – die
            Nummern, die mehrere Quellen melden, zuerst eintragen (die wahrscheinlichsten Spam-Anrufer).</li>
          <li><strong>Handy:</strong> vCard importieren – Spam-Nummern erscheinen im Telefonbuch.</li>
          <li><strong>Call-Blocker-App:</strong> JSON/TXT-URL von RufBlocker eintragen (Android/iOS).</li>
          <li><strong>UniFi Talk:</strong> <em>Settings → Call Settings → Call Blocking</em> – ebenfalls manuell,
            Nummern aus der Top-Liste.</li>
          <li><strong>Am zuverlässigsten:</strong> FRITZ!Box oder IP-Telefonanlage (Asterisk/FreePBX) hinter den
            Speedport bzw. hinter das UniFi-Gateway hängen – dort läuft RufBlocker automatisch.</li>
        </ul>
        <CopyField label="Top-Liste (CSV, manuell eintragen)" url={`${base}/blocklist.top.csv`} />
        <p className="dim" style={{ marginTop: 12 }}>
          Ganzer CSV-Export zum Abtippen der wichtigsten Einträge: <code>/blocklist.csv</code>
        </p>
      </section>

      {status.boxes?.length > 0 && (
        <section className="card">
          <h3>📡 Letzter Box-Push</h3>
          <table>
            <thead><tr><th>Box</th><th>Nummern</th><th>Status</th></tr></thead>
            <tbody>
              {status.boxes.map((b, i) => (
                <tr key={i}>
                  <td>{b.box}</td><td>{b.pushed}</td>
                  <td>{b.error ? `❌ ${b.error}` : `✅ ${b.reused ? 'aktualisiert' : 'neu angelegt'}`}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}

      {status.errors?.length > 0 && (
        <section className="card err">
          <h3>⚠️ Quell-Fehler (vollständige Meldung)</h3>
          <ul>{status.errors.map((e, i) => <li key={i}><code>{e.source}</code><br />{e.type}: {e.error}</li>)}</ul>
        </section>
      )}

      <footer className="dim">
        <a href="/api/docs" target="_blank" rel="noreferrer">API-Dokumentation</a> ·
        RufBlocker läuft lokal – keine Cloud, keine externen Abhängigkeiten.
        {status.version && <> · Version <code>{status.version}</code></>}
      </footer>
    </div>
  )
}
