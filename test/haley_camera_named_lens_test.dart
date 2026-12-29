import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('typed and wake side open the named lens and read back actual facing', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    addTearDown(() => haleyLiveCameraForTest = null);
    final opens = <Object?>[];
    bool? facing;
    var honor = true, available = true;
    h.answers['haley/live_camera.open'] = (args) {
      opens.add(args);
      if (!available) return {
        'ok': false,
        'status': 'NO_FRONT_CAMERA',
        'message': 'This phone has no front camera Haley can use.',
      };
      facing = honor ? (args as Map)['front'] as bool? : false;
      return {'ok': true, 'fresh': false};
    };
    h.answers['haley/live_camera.status'] = (_) => {'ok': facing != null, 'front': facing};
    h.answers['haley/live_camera.caption'] = (_) => {'ok': true};

    await h.screen('use the front camera');
    expect(h.spoken, 'This is the front camera.');
    expect(h.trace.where((x) => x.startsWith('haley/live_camera.') &&
        x != 'haley/live_camera.status'), ['haley/live_camera.open', 'haley/live_camera.caption']);
    expect(h.trace.indexOf('haley/live_camera.caption'), greaterThan(h.trace.lastIndexOf('haley/live_camera.status')));

    await h.card('switch to the back camera');
    expect(h.spoken, 'This is the back camera.');
    expect(opens, [{'mode': 'look', 'front': true}, {'mode': 'look', 'front': false}]);
    expect(h.trace, isNot(contains('haley/live_camera.photo')));

    honor = false;
    await h.card('use the front camera');
    expect(h.spoken, contains('could not confirm'));
    available = false;
    await h.screen('use the front camera');
    expect(h.spoken, contains('no front camera'));
    final before = opens.length;
    await h.card('use the front camera', unlocked: false);
    expect(opens, hasLength(before));
  });

  test('the closed camera does not consume a generic flip or a photo request', () {
    final camera = HaleyLiveCamera();
    expect(camera.parse('flip the camera'), isNull);
    expect(camera.parse('use the front camera')?.single.ask, CameraAsk.turn);
    expect(camera.parse('take a picture using the front camera')?.single.ask, CameraAsk.photo);
  });
}
