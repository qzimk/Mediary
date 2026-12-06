import 'package:mediary/src/imps/pipeline.dart';

void main() {
  final previous = <String, FileFingerprint>{
    'root/a.jpg': const FileFingerprint(rel: 'root/a.jpg', size: 100, modifiedMs: 1000),
    'root/b.md': const FileFingerprint(rel: 'root/b.md', size: 200, modifiedMs: 2000),
    'root/gone.txt': const FileFingerprint(rel: 'root/gone.txt', size: 50, modifiedMs: 3000),
  };
  final incoming = <String, FileFingerprint>{
    'root/a.jpg': const FileFingerprint(rel: 'root/a.jpg', size: 100, modifiedMs: 1000),
    'root/b.md': const FileFingerprint(rel: 'root/b.md', size: 240, modifiedMs: 2500),
    'root/new.png': const FileFingerprint(rel: 'root/new.png', size: 300, modifiedMs: 4000),
  };

  final plan = planChanges(previous: previous, incoming: incoming);
  _expect(plan.unchanged.length == 1 && plan.unchanged.contains('root/a.jpg'), 'unchanged');
  _expect(plan.changed.length == 1 && plan.changed.contains('root/b.md'), 'changed');
  _expect(plan.added.length == 1 && plan.added.contains('root/new.png'), 'added');
  _expect(plan.removed.length == 1 && plan.removed.contains('root/gone.txt'), 'removed');
  _expect(plan.affected == 3, 'affected');

  final engine = ImpsEngine();
  final first = engine.plan('src1', incoming);
  _expect(first.added.length == 3, 'first import treats all as added');
  engine.commit('src1', incoming, duration: const Duration(milliseconds: 1));
  _expect(engine.lastRun?.stateOf(PipelineStage.identification) == TaskState.completed, 'indexed stage');
  _expect(engine.lastRun?.stateOf(PipelineStage.thumbnail) == TaskState.processing, 'thumbnail background');

  final again = engine.plan('src1', incoming);
  _expect(again.isNoop, 'same fingerprints = no work');

  final changed = engine.plan('src1', {
    'root/a.jpg': const FileFingerprint(rel: 'root/a.jpg', size: 100, modifiedMs: 1000),
    'root/b.md': const FileFingerprint(rel: 'root/b.md', size: 999, modifiedMs: 2500),
    'root/new.png': const FileFingerprint(rel: 'root/new.png', size: 300, modifiedMs: 4000),
  });
  _expect(changed.changed.length == 1 && changed.changed.contains('root/b.md'), 'incremental update');

  engine.forgetSource('src1');
  _expect(engine.trackedFiles == 0, 'forget source');
  print('pipeline checks: OK');
}

void _expect(bool ok, String label) {
  if (!ok) throw StateError('pipeline check failed: $label');
}
