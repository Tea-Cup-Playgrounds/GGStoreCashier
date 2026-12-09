import { useEffect, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Download, MapPin, Plus, RefreshCw } from 'lucide-react';
import { api, apiObjectUrl, errorMessage } from '../../api/client';
import type {
  AttendanceBoard,
  AttendanceDevice,
  AttendanceEvent,
  AttendanceRecap,
  AttendanceSiteRow,
  AttendanceSiteSettings,
} from '../../api/types';
import { useAuth } from '../../auth/AuthContext';
import { LocationSelect, useLocationChoice } from '../../lib/locations';
import { downloadCsv } from '../../lib/csv';
import { formatDateTime, today } from '../../lib/format';
import {
  Badge,
  Button,
  Card,
  Checkbox,
  ConfirmButton,
  DataTable,
  Field,
  Input,
  Modal,
  PageHeader,
  QueryState,
  Select,
  Stat,
  Toolbar,
  useToast,
  type Tone,
} from '../../components/ui';

// Absensi in the back office: today's board, the review queue, the monthly recap, devices, and the
// per-location settings (geofence, required proofs). The checks themselves run in the API
// (API/src/services/attendance.js); these pages show what they found and let managers decide.

const VIEW = ['attendance.view_location', 'attendance.manage'];

const time = (value?: string | null) =>
  value ? new Date(value).toLocaleTimeString('id-ID', { hour: '2-digit', minute: '2-digit' }) : '—';
const duration = (minutes: number) => (minutes > 0 ? `${Math.floor(minutes / 60)} j ${String(minutes % 60).padStart(2, '0')} m` : '—');
const mapsUrl = (lat: number, lng: number) => `https://www.google.com/maps?q=${lat},${lng}`;

const STATUS: Record<AttendanceEvent['status'], [string, Tone]> = {
  accepted: ['Diterima', 'green'],
  flagged: ['Perlu dicek', 'amber'],
  rejected: ['Ditolak', 'red'],
  void: ['Dibatalkan', 'gray'],
};
const DAY_STATUS: Record<'absent' | 'working' | 'done', [string, Tone]> = {
  absent: ['Belum absen', 'gray'],
  working: ['Sedang bekerja', 'blue'],
  done: ['Sudah pulang', 'green'],
};
const SOURCE: Record<AttendanceEvent['source'], string> = { phone: 'HP pribadi', kiosk: 'Kios toko', manual: 'Manual' };
const FLAG_SHORT: Record<string, string> = {
  mock_location: 'Fake GPS',
  outside_geofence: 'Di luar area',
  no_location: 'Tanpa GPS',
  qr_missing: 'Tanpa QR',
  qr_invalid: 'QR salah',
  low_accuracy: 'GPS kurang akurat',
  static_location: 'GPS tidak bergerak',
  stale_location: 'GPS lama',
  few_samples: 'Sampel GPS sedikit',
  clock_skew: 'Jam HP beda',
  liveness_unverified: 'Wajah tidak dicek',
  liveness_failed: 'Cek wajah gagal',
  kiosk_outside: 'Kios di luar area',
  manual: 'Manual',
};

export function FlagBadges({ codes }: { codes: string[] }) {
  if (codes.length === 0) return <span className="text-stone-400">—</span>;
  return (
    <span className="flex flex-wrap gap-1">
      {codes.map((c) => (
        <Badge key={c} tone={c === 'manual' ? 'blue' : ['mock_location', 'outside_geofence', 'qr_invalid', 'qr_missing', 'no_location'].includes(c) ? 'red' : 'amber'}>
          {FLAG_SHORT[c] ?? c}
        </Badge>
      ))}
    </span>
  );
}

/** The selfie of an event, fetched with the session (it is never public). */
function Selfie({ event, className = 'h-40 w-32' }: { event: AttendanceEvent; className?: string }) {
  const [url, setUrl] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    if (!event.has_selfie) return;
    let objectUrl: string | null = null;
    let alive = true;
    apiObjectUrl(`/attendance/events/${event.id}/selfie`)
      .then((u) => {
        objectUrl = u;
        if (alive) setUrl(u);
        else URL.revokeObjectURL(u);
      })
      .catch((e) => alive && setError(errorMessage(e)));
    return () => {
      alive = false;
      if (objectUrl) URL.revokeObjectURL(objectUrl);
    };
  }, [event.id, event.has_selfie]);
  const box = `${className} flex items-center justify-center rounded-lg border-2 border-ink-900 bg-stone-100 text-center text-xs text-stone-500`;
  if (!event.has_selfie) return <div className={box}>{event.selfie_purged_at ? 'Foto dihapus (90 hari)' : 'Tanpa foto'}</div>;
  if (error) return <div className={box}>{error}</div>;
  if (!url) return <div className={box}>Memuat…</div>;
  return <img src={url} alt={`Selfie ${event.user_name}`} className={`${className} rounded-lg border-2 border-ink-900 object-cover`} />;
}

/** One clock-in / clock-out with everything the checks recorded, and the manager's actions. */
export function EventDialog({ event, onClose, onChanged }: { event: AttendanceEvent; onClose: () => void; onChanged: () => void }) {
  const { access, user } = useAuth();
  const toast = useToast();
  const [note, setNote] = useState('');
  const canManage = access.can('attendance.manage', event.location_id) && event.user_id !== user?.id;
  const act = async (path: string, body: object, message: string) => {
    await api(`/attendance/events/${event.id}/${path}`, { method: 'POST', body });
    toast.success(message);
    onChanged();
    onClose();
  };
  return (
    <Modal
      open
      wide
      onClose={onClose}
      title={`${event.type === 'in' ? 'Absen masuk' : 'Absen pulang'} · ${event.user_name}`}
      footer={
        <>
          {canManage && event.status === 'flagged' && (
            <>
              <Input className="w-64" placeholder="Catatan (wajib untuk menolak)" value={note} onChange={(e) => setNote(e.target.value)} />
              <ConfirmButton
                label="Tolak"
                title="Tolak absen ini?"
                message="Absen tidak dihitung. Karyawan melihat alasannya."
                disabled={!note.trim()}
                onConfirm={() => act('review', { decision: 'reject', note: note.trim() }, 'Absen ditolak')}
              />
              <Button variant="primary" onClick={() => act('review', { decision: 'approve', note: note.trim() }, 'Absen disetujui').catch((e) => toast.error(errorMessage(e)))}>
                Setujui
              </Button>
            </>
          )}
          {canManage && ['accepted', 'flagged'].includes(event.status) && (
            <ConfirmButton
              label="Batalkan"
              title="Batalkan absen ini?"
              message={
                <div className="space-y-2">
                  <p>Absen tetap tercatat sebagai dibatalkan beserta alasannya.</p>
                  <Input placeholder="Alasan pembatalan" value={note} onChange={(e) => setNote(e.target.value)} />
                </div>
              }
              disabled={!note.trim() && event.status === 'accepted'}
              onConfirm={() => act('void', { reason: note.trim() || 'Dibatalkan manajer' }, 'Absen dibatalkan')}
            />
          )}
          <div className="flex-1" />
          <Button onClick={onClose}>Tutup</Button>
        </>
      }
    >
      <div className="grid gap-5 sm:grid-cols-[auto_1fr]">
        <Selfie event={event} className="h-56 w-44" />
        <dl className="grid grid-cols-[9rem_1fr] gap-x-3 gap-y-1.5 text-sm">
          <dt className="text-stone-500">Status</dt>
          <dd><Badge tone={STATUS[event.status][1]}>{STATUS[event.status][0]}</Badge> <span className="text-stone-500">skor risiko {event.risk_score}</span></dd>
          <dt className="text-stone-500">Waktu server</dt>
          <dd>{formatDateTime(event.occurred_at)}</dd>
          <dt className="text-stone-500">Lokasi</dt>
          <dd>{event.location_name} ({event.location_code})</dd>
          <dt className="text-stone-500">Cara</dt>
          <dd>{SOURCE[event.source]}{event.device_label ? ` · ${event.device_label}` : ''}{event.device_platform ? ` (${event.device_platform})` : ''}</dd>
          {event.latitude !== null && event.longitude !== null && (
            <>
              <dt className="text-stone-500">GPS</dt>
              <dd>
                <a className="underline" href={mapsUrl(event.latitude, event.longitude)} target="_blank" rel="noreferrer">
                  {event.latitude.toFixed(6)}, {event.longitude.toFixed(6)}
                </a>
                {' · '}{event.distance_m ?? '—'} m dari titik toko · akurasi {event.accuracy_m ?? '—'} m · {event.gps_samples?.length ?? 0} sampel
              </dd>
            </>
          )}
          {event.qr_ok !== null && (
            <>
              <dt className="text-stone-500">QR toko</dt>
              <dd>{event.qr_ok ? 'Valid' : 'Tidak valid / tidak dipindai'}</dd>
            </>
          )}
          {event.device_time && (
            <>
              <dt className="text-stone-500">Jam di HP</dt>
              <dd>{formatDateTime(event.device_time)}</dd>
            </>
          )}
          <dt className="text-stone-500">Cek wajah hidup</dt>
          <dd>{event.liveness ? (event.liveness.passed ? 'Lolos' : event.liveness.checked ? 'Gagal' : 'Tidak berjalan') : '—'}</dd>
          {event.created_by_name && event.created_by !== event.user_id && (
            <>
              <dt className="text-stone-500">Dicatat oleh</dt>
              <dd>{event.created_by_name}</dd>
            </>
          )}
          {event.note && (
            <>
              <dt className="text-stone-500">Catatan</dt>
              <dd>{event.note}</dd>
            </>
          )}
          {event.reviewed_by_name && (
            <>
              <dt className="text-stone-500">Diperiksa</dt>
              <dd>{event.reviewed_by_name}, {formatDateTime(event.reviewed_at)}{event.review_note ? ` — ${event.review_note}` : ''}</dd>
            </>
          )}
          {event.voided_by_name && (
            <>
              <dt className="text-stone-500">Dibatalkan</dt>
              <dd>{event.voided_by_name}, {formatDateTime(event.voided_at)} — {event.void_reason}</dd>
            </>
          )}
          {event.ip && (
            <>
              <dt className="text-stone-500">IP</dt>
              <dd className="font-mono text-xs">{event.ip}</dd>
            </>
          )}
        </dl>
      </div>
      {event.flags.length > 0 && (
        <div className="mt-4 rounded-lg border-2 border-ink-900 p-3">
          <p className="mb-2 text-sm font-semibold">Hasil pemeriksaan</p>
          <ul className="space-y-1 text-sm">
            {event.flags.map((f) => (
              <li key={f.code} className="flex items-center gap-2">
                <Badge tone={f.code === 'manual' ? 'blue' : f.hard ? 'red' : 'amber'}>{f.hard ? 'Ditolak' : f.code === 'manual' ? 'Info' : 'Perlu dicek'}</Badge>
                {f.label}
              </li>
            ))}
          </ul>
        </div>
      )}
    </Modal>
  );
}

/** A manager records a clock-in/out for someone who couldn't (always marked as manual). */
function ManualDialog({ locationId, people, onClose }: { locationId: number; people: Array<{ user_id: number; name: string }>; onClose: () => void }) {
  const { user } = useAuth();
  const qc = useQueryClient();
  const toast = useToast();
  const now = new Date();
  const local = `${today()}T${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
  const [userId, setUserId] = useState('');
  const [type, setType] = useState<'in' | 'out'>('in');
  const [at, setAt] = useState(local);
  const [reason, setReason] = useState('');
  const save = useMutation({
    mutationFn: () =>
      api('/attendance/manual', { method: 'POST', body: { user_id: Number(userId), location_id: locationId, type, occurred_at: new Date(at).toISOString(), reason: reason.trim() } }),
    onSuccess: () => {
      toast.success('Absen manual dicatat');
      qc.invalidateQueries({ queryKey: ['attendance'] });
      onClose();
    },
    onError: (e) => toast.error(errorMessage(e)),
  });
  return (
    <Modal
      open
      onClose={onClose}
      title="Absen manual"
      footer={
        <>
          <Button onClick={onClose}>Batal</Button>
          <Button variant="primary" loading={save.isPending} disabled={!userId || !reason.trim()} onClick={() => save.mutate()}>Simpan</Button>
        </>
      }
    >
      <p className="mb-4 text-sm text-stone-600">
        Untuk karyawan yang tidak bisa absen sendiri (HP rusak, tanpa sinyal). Selalu ditandai <b>manual</b> dengan nama Anda dan alasannya, dan terlihat oleh owner. Paling lama 7 hari ke belakang.
      </p>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Karyawan">
          <Select value={userId} onChange={(e) => setUserId(e.target.value)}>
            <option value="">Pilih…</option>
            {people.filter((p) => p.user_id !== user?.id).map((p) => <option key={p.user_id} value={p.user_id}>{p.name}</option>)}
          </Select>
        </Field>
        <Field label="Jenis">
          <Select value={type} onChange={(e) => setType(e.target.value as 'in' | 'out')}>
            <option value="in">Absen masuk</option>
            <option value="out">Absen pulang</option>
          </Select>
        </Field>
        <Field label="Waktu"><Input type="datetime-local" value={at} max={local} onChange={(e) => setAt(e.target.value)} /></Field>
        <Field label="Alasan"><Input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="mis. HP karyawan rusak" /></Field>
      </div>
    </Modal>
  );
}

// ── Kehadiran (board) ──

export function AttendanceBoardPage() {
  const { access } = useAuth();
  const qc = useQueryClient();
  const choice = useLocationChoice(VIEW);
  const [date, setDate] = useState(today());
  const [person, setPerson] = useState<number | null>(null);
  const [event, setEvent] = useState<AttendanceEvent | null>(null);
  const [manual, setManual] = useState(false);
  const board = useQuery({
    queryKey: ['attendance', 'board', choice.locationId, date],
    queryFn: () => api<AttendanceBoard>('/attendance/board', { query: { location_id: choice.locationId, date } }),
    enabled: choice.locationId !== null,
    refetchInterval: date === today() ? 30_000 : false,
  });
  const b = board.data;
  const selected = b?.people.find((p) => p.user_id === person) ?? null;
  const canManage = choice.locationId !== null && access.can('attendance.manage', choice.locationId);
  const refresh = () => qc.invalidateQueries({ queryKey: ['attendance'] });

  return (
    <>
      <PageHeader
        title="Kehadiran"
        description="Siapa yang sudah absen hari ini. Waktu selalu dari server; absen yang mencurigakan ditandai dan ditolak otomatis."
        actions={
          <>
            <Button icon={<RefreshCw className="size-4" />} onClick={() => board.refetch()}>Muat ulang</Button>
            {canManage && b && <Button variant="primary" icon={<Plus className="size-4" />} onClick={() => setManual(true)}>Absen manual</Button>}
          </>
        }
      />
      <Toolbar>
        <LocationSelect choice={choice} />
        <Field label="Tanggal" className="w-44"><Input type="date" value={date} max={today()} onChange={(e) => setDate(e.target.value)} /></Field>
      </Toolbar>
      {choice.locationId === null ? (
        <Card><p className="text-sm text-stone-600">Pilih lokasi.</p></Card>
      ) : (
        <QueryState query={board}>
          {b && (
            <>
              {!b.site?.enabled && (
                <Card className="mb-4"><p className="text-sm text-amber-800">Absensi belum diaktifkan di lokasi ini. Owner mengaturnya di <b>Lokasi Absensi</b>.</p></Card>
              )}
              <div className="mb-4 grid gap-4 sm:grid-cols-4">
                <Stat label="Sedang bekerja" value={b.people.filter((p) => p.status === 'working').length} />
                <Stat label="Sudah pulang" value={b.people.filter((p) => p.status === 'done').length} />
                <Stat label="Belum absen" value={b.people.filter((p) => p.status === 'absent').length} />
                <Stat label="Perlu dicek / ditolak" value={`${b.people.reduce((s, p) => s + p.pending_review, 0)} / ${b.people.reduce((s, p) => s + p.rejected, 0)}`} />
              </div>
              <DataTable
                rows={b.people}
                rowKey={(p) => p.user_id}
                onRowClick={(p) => setPerson(p.user_id)}
                empty="Belum ada karyawan yang terdaftar absen di lokasi ini"
                columns={[
                  { header: 'Karyawan', cell: (p) => <span className="font-medium">{p.name}</span> },
                  { header: 'Status', cell: (p) => <Badge tone={DAY_STATUS[p.status][1]}>{DAY_STATUS[p.status][0]}</Badge> },
                  { header: 'Masuk', cell: (p) => time(p.first_in) },
                  { header: 'Pulang', cell: (p) => time(p.last_out) },
                  { header: 'Durasi', align: 'right', cell: (p) => duration(p.minutes) },
                  { header: 'Tanda', cell: (p) => <FlagBadges codes={p.flags} /> },
                  {
                    header: '',
                    cell: (p) => (
                      <span className="flex gap-1">
                        {p.pending_review > 0 && <Badge tone="amber">{p.pending_review} perlu dicek</Badge>}
                        {p.rejected > 0 && <Badge tone="red">{p.rejected} ditolak</Badge>}
                        {p.has_pin === false && <Badge>Belum ada PIN</Badge>}
                      </span>
                    ),
                  },
                ]}
              />
            </>
          )}
        </QueryState>
      )}
      {selected && (
        <Modal open wide onClose={() => setPerson(null)} title={`${selected.name} · ${b?.date}`} footer={<Button onClick={() => setPerson(null)}>Tutup</Button>}>
          <DataTable
            rows={selected.events}
            rowKey={(e) => e.id}
            onRowClick={(e) => setEvent(e)}
            empty="Tidak ada absen pada tanggal ini"
            columns={[
              { header: 'Foto', cell: (e) => <Selfie event={e} className="h-14 w-11" /> },
              { header: 'Waktu', cell: (e) => time(e.occurred_at) },
              { header: 'Jenis', cell: (e) => (e.type === 'in' ? 'Masuk' : 'Pulang') },
              { header: 'Cara', cell: (e) => SOURCE[e.source] },
              { header: 'Status', cell: (e) => <Badge tone={STATUS[e.status][1]}>{STATUS[e.status][0]}</Badge> },
              { header: 'Tanda', cell: (e) => <FlagBadges codes={e.flags.map((f) => f.code)} /> },
            ]}
          />
        </Modal>
      )}
      {event && <EventDialog event={event} onClose={() => setEvent(null)} onChanged={refresh} />}
      {manual && b && choice.locationId !== null && <ManualDialog locationId={choice.locationId} people={b.people} onClose={() => setManual(false)} />}
    </>
  );
}

// ── Perlu Dicek (review queue) ──

export function AttendanceReviewPage() {
  const qc = useQueryClient();
  const choice = useLocationChoice(VIEW, { allowAll: true });
  const [status, setStatus] = useState<'flagged' | 'rejected' | ''>('flagged');
  const [from, setFrom] = useState(() => {
    const d = new Date(Date.now() - 30 * 864e5);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  });
  const [event, setEvent] = useState<AttendanceEvent | null>(null);
  const events = useQuery({
    queryKey: ['attendance', 'events', choice.locationId, status, from],
    queryFn: () => api<{ events: AttendanceEvent[] }>('/attendance/events', { query: { location_id: choice.locationId, status, from } }).then((r) => r.events),
  });
  return (
    <>
      <PageHeader
        title="Perlu Dicek"
        description="Absen dengan tanda mencurigakan menunggu keputusan manajer. Absen yang ditolak otomatis (fake GPS, di luar area, tanpa QR) juga tersimpan di sini sebagai jejak."
      />
      <Toolbar>
        <LocationSelect choice={choice} />
        <Field label="Tampilkan" className="w-48">
          <Select value={status} onChange={(e) => setStatus(e.target.value as typeof status)}>
            <option value="flagged">Perlu dicek</option>
            <option value="rejected">Ditolak</option>
            <option value="">Semua</option>
          </Select>
        </Field>
        <Field label="Sejak" className="w-44"><Input type="date" value={from} max={today()} onChange={(e) => setFrom(e.target.value)} /></Field>
      </Toolbar>
      <QueryState query={events}>
        <DataTable
          rows={events.data ?? []}
          rowKey={(e) => e.id}
          onRowClick={setEvent}
          empty={status === 'flagged' ? 'Tidak ada absen yang perlu dicek' : 'Tidak ada data'}
          columns={[
            { header: 'Foto', cell: (e) => <Selfie event={e} className="h-14 w-11" /> },
            { header: 'Waktu', cell: (e) => formatDateTime(e.occurred_at) },
            { header: 'Karyawan', cell: (e) => <span className="font-medium">{e.user_name}</span> },
            { header: 'Lokasi', cell: (e) => e.location_code },
            { header: 'Jenis', cell: (e) => (e.type === 'in' ? 'Masuk' : 'Pulang') },
            { header: 'Status', cell: (e) => <Badge tone={STATUS[e.status][1]}>{STATUS[e.status][0]}</Badge> },
            { header: 'Tanda', cell: (e) => <FlagBadges codes={e.flags.map((f) => f.code)} /> },
            { header: 'Skor', align: 'right', cell: (e) => e.risk_score },
          ]}
        />
      </QueryState>
      {event && <EventDialog event={event} onClose={() => setEvent(null)} onChanged={() => qc.invalidateQueries({ queryKey: ['attendance'] })} />}
    </>
  );
}

// ── Rekap ──

export function AttendanceRecapPage() {
  const choice = useLocationChoice(VIEW);
  const [month, setMonth] = useState(today().slice(0, 7));
  const [person, setPerson] = useState<number | null>(null);
  const recap = useQuery({
    queryKey: ['attendance', 'recap', choice.locationId, month],
    queryFn: () => api<AttendanceRecap>('/attendance/recap', { query: { location_id: choice.locationId, month } }),
    enabled: choice.locationId !== null,
  });
  const r = recap.data;
  const selected = r?.people.find((p) => p.user_id === person) ?? null;
  const exportCsv = () =>
    r &&
    downloadCsv(
      `rekap-absensi-${month}`,
      ['Karyawan', 'Hari hadir', 'Total jam', 'Hari bertanda', 'Perlu dicek', 'Ditolak', 'Manual'],
      r.people.map((p) => [p.name, p.days_present, Math.round((p.minutes / 60) * 10) / 10, p.flagged_days, p.pending_review, p.rejected, p.manual]),
    );
  return (
    <>
      <PageHeader
        title="Rekap Absensi"
        description="Hari hadir dan jam kerja per karyawan dalam sebulan. Absen yang ditolak atau dibatalkan tidak dihitung."
        actions={<Button icon={<Download className="size-4" />} disabled={!r?.people.length} onClick={exportCsv}>CSV</Button>}
      />
      <Toolbar>
        <LocationSelect choice={choice} />
        <Field label="Bulan" className="w-44"><Input type="month" value={month} max={today().slice(0, 7)} onChange={(e) => setMonth(e.target.value)} /></Field>
      </Toolbar>
      <QueryState query={recap}>
        <DataTable
          rows={r?.people ?? []}
          rowKey={(p) => p.user_id}
          onRowClick={(p) => setPerson(p.user_id)}
          empty="Tidak ada data"
          columns={[
            { header: 'Karyawan', cell: (p) => <span className="font-medium">{p.name}</span> },
            { header: 'Hari hadir', align: 'right', cell: (p) => p.days_present },
            { header: 'Total jam', align: 'right', cell: (p) => duration(p.minutes) },
            { header: 'Hari bertanda', align: 'right', cell: (p) => (p.flagged_days ? <Badge tone="amber">{p.flagged_days}</Badge> : 0) },
            { header: 'Perlu dicek', align: 'right', cell: (p) => (p.pending_review ? <Badge tone="amber">{p.pending_review}</Badge> : 0) },
            { header: 'Ditolak', align: 'right', cell: (p) => (p.rejected ? <Badge tone="red">{p.rejected}</Badge> : 0) },
            { header: 'Manual', align: 'right', cell: (p) => (p.manual ? <Badge tone="blue">{p.manual}</Badge> : 0) },
          ]}
        />
      </QueryState>
      {selected && (
        <Modal open wide onClose={() => setPerson(null)} title={`${selected.name} · ${month}`} footer={<Button onClick={() => setPerson(null)}>Tutup</Button>}>
          <DataTable
            rows={selected.days}
            rowKey={(d) => d.date}
            empty="Tidak ada absen bulan ini"
            columns={[
              { header: 'Tanggal', cell: (d) => new Date(`${d.date}T00:00:00`).toLocaleDateString('id-ID', { weekday: 'short', day: 'numeric', month: 'short' }) },
              { header: 'Masuk', cell: (d) => time(d.first_in) },
              { header: 'Pulang', cell: (d) => time(d.last_out) },
              { header: 'Durasi', align: 'right', cell: (d) => duration(d.minutes) },
              { header: 'Tanda', cell: (d) => <FlagBadges codes={d.flags} /> },
              { header: '', cell: (d) => <span className="flex gap-1">{d.pending_review > 0 && <Badge tone="amber">{d.pending_review} perlu dicek</Badge>}{d.rejected > 0 && <Badge tone="red">{d.rejected} ditolak</Badge>}</span> },
            ]}
          />
        </Modal>
      )}
    </>
  );
}

// ── Perangkat ──

const DEVICE_STATUS: Record<AttendanceDevice['status'], [string, Tone]> = {
  pending: ['Menunggu persetujuan', 'amber'],
  active: ['Aktif', 'green'],
  revoked: ['Dicabut', 'gray'],
};

export function AttendanceDevicesPage() {
  const qc = useQueryClient();
  const toast = useToast();
  const [status, setStatus] = useState<'pending' | 'active' | 'revoked' | ''>('');
  const [reason, setReason] = useState('');
  // Owners have nobody above them: they manage their own phone, and only they may remove a device.
  const isOwner = useAuth().access.isOwner;
  const devices = useQuery({
    queryKey: ['attendance', 'devices', status],
    queryFn: () => api<{ devices: AttendanceDevice[] }>('/attendance/devices', { query: { status } }).then((r) => r.devices),
  });
  const done = (message: string) => {
    toast.success(message);
    qc.invalidateQueries({ queryKey: ['attendance', 'devices'] });
  };
  return (
    <>
      <PageHeader
        title="Perangkat Absensi"
        description={`Satu HP untuk satu karyawan: HP baru baru bisa dipakai absen setelah disetujui, dan menggantikan HP lama. Kios adalah tablet toko yang terdaftar ke satu lokasi.${
          isOwner ? ' Cabut menghentikan pemakaian dan menyimpan riwayatnya; Hapus membuang perangkat sepenuhnya agar didaftarkan dari awal.' : ''
        }`}
      />
      <Toolbar>
        <Field label="Status" className="w-56">
          <Select value={status} onChange={(e) => setStatus(e.target.value as typeof status)}>
            <option value="">Semua</option>
            <option value="pending">Menunggu persetujuan</option>
            <option value="active">Aktif</option>
            <option value="revoked">Dicabut</option>
          </Select>
        </Field>
      </Toolbar>
      <QueryState query={devices}>
        <DataTable
          rows={devices.data ?? []}
          rowKey={(d) => d.id}
          empty="Belum ada perangkat"
          columns={[
            {
              header: 'Perangkat',
              cell: (d) => (
                <div>
                  <div className="font-medium">{d.label ?? (d.kind === 'kiosk' ? 'Tablet toko' : 'HP')}</div>
                  <div className="font-mono text-xs text-stone-500">{d.platform ?? '?'} · {d.device_uid.slice(0, 13)}…</div>
                </div>
              ),
            },
            { header: 'Jenis', cell: (d) => (d.kind === 'kiosk' ? <Badge tone="blue">Kios {d.location_code}</Badge> : 'HP pribadi') },
            { header: 'Karyawan', cell: (d) => (d.kind === 'kiosk' ? '—' : `${d.user_name ?? '?'}${d.user_locations.length ? ` (${d.user_locations.join(', ')})` : ''}`) },
            { header: 'Status', cell: (d) => <Badge tone={DEVICE_STATUS[d.status][1]}>{DEVICE_STATUS[d.status][0]}</Badge> },
            { header: 'Diminta', cell: (d) => formatDateTime(d.requested_at) },
            {
              header: 'Keterangan',
              cell: (d) =>
                d.status === 'revoked'
                  ? `${d.revoke_reason ?? ''}${d.revoked_by_name ? ` (${d.revoked_by_name})` : ''}`
                  : d.approved_by_name
                    ? `Disetujui ${d.approved_by_name}${d.last_seen_at ? `, terakhir dipakai ${formatDateTime(d.last_seen_at)}` : ''}`
                    : '',
            },
            {
              header: '',
              cell: (d) =>
                d.is_self && !isOwner ? (
                  <span className="text-xs text-stone-500">Disetujui atasan Anda</span>
                ) : (
                  <span className="flex gap-2">
                    {d.status === 'pending' && d.kind === 'personal' && (
                      <ConfirmButton
                        size="sm"
                        variant="primary"
                        confirmVariant="primary"
                        label="Setujui"
                        title={`Setujui HP ${d.user_name}?`}
                        message="Pastikan HP ini benar milik karyawan tersebut (sebaiknya disetujui saat orangnya ada di depan Anda). HP lama yang aktif akan dicabut."
                        onConfirm={async () => {
                          await api(`/attendance/devices/${d.id}/approve`, { method: 'POST' });
                          done('Perangkat disetujui');
                        }}
                      />
                    )}
                    {d.status !== 'revoked' && (
                      <ConfirmButton
                        size="sm"
                        label="Cabut"
                        title="Cabut perangkat ini?"
                        message={
                          <div className="space-y-2">
                            <p>Perangkat ini tidak bisa dipakai absen lagi.</p>
                            <Input placeholder="Alasan" value={reason} onChange={(e) => setReason(e.target.value)} />
                          </div>
                        }
                        onConfirm={async () => {
                          await api(`/attendance/devices/${d.id}/revoke`, { method: 'POST', body: { reason: reason.trim() || 'Dicabut manajer' } });
                          setReason('');
                          done('Perangkat dicabut');
                        }}
                      />
                    )}
                    {isOwner && (
                      <ConfirmButton
                        size="sm"
                        label="Hapus"
                        confirmLabel="Hapus"
                        title={`Hapus ${d.kind === 'kiosk' ? `kios ${d.location_code ?? ''}` : `HP ${d.is_self ? 'Anda' : d.user_name ?? ''}`}?`}
                        message="Perangkat dihapus dari daftar dan harus didaftarkan ulang dari awal. Riwayat absen tetap tersimpan. Untuk sekadar menghentikan pemakaian, gunakan Cabut."
                        onConfirm={async () => {
                          await api(`/attendance/devices/${d.id}`, { method: 'DELETE' });
                          done('Perangkat dihapus');
                        }}
                      />
                    )}
                  </span>
                ),
            },
          ]}
        />
      </QueryState>
    </>
  );
}

// ── Lokasi Absensi (owner) ──

export function AttendanceSitesPage() {
  const sites = useQuery({
    queryKey: ['attendance', 'sites'],
    queryFn: () => api<{ sites: AttendanceSiteRow[]; can_edit: boolean }>('/attendance/sites'),
  });
  return (
    <>
      <PageHeader
        title="Lokasi Absensi"
        description="Titik dan radius tiap lokasi, serta bukti yang wajib saat absen. Hanya owner yang dapat mengubahnya, supaya radius tidak dilebarkan sendiri."
      />
      <QueryState query={sites}>
        <div className="grid gap-5 lg:grid-cols-2">
          {sites.data?.sites.map((s) => <SiteCard key={s.id} row={s} canEdit={!!sites.data?.can_edit} />)}
        </div>
      </QueryState>
    </>
  );
}

function SiteCard({ row, canEdit }: { row: AttendanceSiteRow; canEdit: boolean }) {
  const qc = useQueryClient();
  const toast = useToast();
  const initial: AttendanceSiteSettings = row.site ?? {
    enabled: false, latitude: null, longitude: null, radius_m: 100, require_selfie: true, require_qr: true, require_for_shift: true,
  };
  const [form, setForm] = useState({
    ...initial,
    latitude: initial.latitude === null ? '' : String(initial.latitude),
    longitude: initial.longitude === null ? '' : String(initial.longitude),
    radius_m: String(initial.radius_m),
  });
  const set = (patch: Partial<typeof form>) => setForm((f) => ({ ...f, ...patch }));
  const save = useMutation({
    mutationFn: (extra: { regenerate_qr?: boolean } = {}) =>
      api<{ message: string }>(`/attendance/sites/${row.id}`, {
        method: 'PUT',
        body: { ...form, latitude: form.latitude === '' ? null : Number(form.latitude), longitude: form.longitude === '' ? null : Number(form.longitude), radius_m: Number(form.radius_m), ...extra },
      }),
    onSuccess: (r) => {
      toast.success(r.message);
      qc.invalidateQueries({ queryKey: ['attendance'] });
    },
    onError: (e) => toast.error(errorMessage(e)),
  });
  const useBrowserLocation = () => {
    if (!navigator.geolocation) return toast.error('Browser tidak mendukung lokasi');
    navigator.geolocation.getCurrentPosition(
      (p) => {
        set({ latitude: p.coords.latitude.toFixed(7), longitude: p.coords.longitude.toFixed(7) });
        toast.success(`Lokasi diambil (akurasi ± ${Math.round(p.coords.accuracy)} m). Simpan untuk menerapkan.`);
      },
      () => toast.error('Izin lokasi ditolak atau lokasi tidak tersedia'),
      { enableHighAccuracy: true, timeout: 15000 },
    );
  };
  const hasPoint = form.latitude !== '' && form.longitude !== '';
  return (
    <Card
      title={<span className="flex items-center gap-2">{row.name} <span className="font-mono text-xs text-stone-500">{row.code}</span></span>}
      actions={<Badge tone={initial.enabled ? 'green' : 'gray'}>{initial.enabled ? 'Aktif' : 'Nonaktif'}</Badge>}
    >
      <div className="grid gap-3 sm:grid-cols-3">
        <Field label="Lintang (latitude)"><Input value={form.latitude} disabled={!canEdit} onChange={(e) => set({ latitude: e.target.value })} placeholder="-5.1477" /></Field>
        <Field label="Bujur (longitude)"><Input value={form.longitude} disabled={!canEdit} onChange={(e) => set({ longitude: e.target.value })} placeholder="119.4327" /></Field>
        <Field label="Radius (m)" hint="30–2000"><Input type="number" min={30} max={2000} value={form.radius_m} disabled={!canEdit} onChange={(e) => set({ radius_m: e.target.value })} /></Field>
      </div>
      <div className="mt-2 flex flex-wrap gap-2">
        {canEdit && <Button size="sm" icon={<MapPin className="size-4" />} onClick={useBrowserLocation}>Pakai lokasi saya sekarang</Button>}
        {hasPoint && (
          <a className="inline-flex items-center text-sm underline" href={mapsUrl(Number(form.latitude), Number(form.longitude))} target="_blank" rel="noreferrer">
            Lihat di Google Maps
          </a>
        )}
      </div>
      <div className="mt-4 space-y-2">
        <Checkbox label="Aktifkan absensi di lokasi ini" checked={form.enabled} disabled={!canEdit} onChange={(e) => set({ enabled: e.target.checked })} />
        <Checkbox label="Wajib selfie dengan cek wajah hidup" checked={form.require_selfie} disabled={!canEdit} onChange={(e) => set({ require_selfie: e.target.checked })} />
        <Checkbox label="Absen dari HP pribadi wajib memindai QR di tablet toko" checked={form.require_qr} disabled={!canEdit} onChange={(e) => set({ require_qr: e.target.checked })} />
        <Checkbox label="Shift kasir hanya bisa dibuka oleh yang sudah absen masuk" checked={form.require_for_shift} disabled={!canEdit} onChange={(e) => set({ require_for_shift: e.target.checked })} />
      </div>
      <p className="mt-3 text-xs text-stone-500">
        Kios: {row.kiosks ? `${row.kiosks} tablet terdaftar${row.kiosk_last_seen_at ? `, terakhir aktif ${formatDateTime(row.kiosk_last_seen_at)}` : ''}` : 'belum ada (daftarkan dari aplikasi di tablet toko: Absensi → Jadikan kios)'}.
      </p>
      {canEdit && (
        <div className="mt-4 flex flex-wrap justify-end gap-2">
          {row.site && (
            <ConfirmButton
              size="sm"
              label="Buat ulang kunci QR"
              title="Buat ulang kunci QR?"
              message="QR yang sedang tampil di kios langsung tidak berlaku. Gunakan jika curiga kuncinya bocor."
              onConfirm={() => save.mutateAsync({ regenerate_qr: true })}
            />
          )}
          <Button variant="primary" loading={save.isPending} disabled={form.enabled && !hasPoint} onClick={() => save.mutate({})}>Simpan</Button>
        </div>
      )}
    </Card>
  );
}
