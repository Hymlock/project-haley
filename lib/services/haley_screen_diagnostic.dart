import 'package:flutter/foundation.dart';

/// Keep diagnostic labels and layout measurements, never free-form exception text.
String haleyScreenDiagnostic(FlutterErrorDetails details) {
  final exception = details.exception;
  final overflow = exception is FlutterError
      ? RegExp(
          r'^A RenderFlex overflowed by ([0-9]{1,8}(?:\.[0-9]{1,3})?) pixels? on the (top|bottom|left|right)\.$',
        ).firstMatch(exception.message.split('\n').first)
      : null;
  if (overflow != null) {
    return 'screen error: RenderFlex overflow by ${overflow[1]} px on ${overflow[2]}';
  }
  // The library label ("widgets library", "rendering library") is Flutter's own fixed text, from a fixed list.
  final library = const {'widgets library', 'rendering library', 'painting library', 'gestures library', 'services library', 'scheduler library', 'animation library', 'image resource service', 'Flutter framework'}.contains(details.library) ? ' [${details.library}]' : '';
  // Where in Haley's own code it happened: a file name and line from the stack, which is code,
  // not anything the owner typed or said. Two of these appeared at every start with no clue.
  final stack = '${details.stack ?? ''}';
  final at = RegExp(r'package:private_agent/([\w/]+\.dart):(\d+)').firstMatch(stack) ??
      // None of her own code in the stack: the first place in Flutter that is not the error itself.
      RegExp(r'package:(flutter/src/(?!foundation/)[\w/]+\.dart):(\d+)').firstMatch(stack);
  // What Flutter was doing, when it is one of its own plain phrases ("during layout").
  final doing = RegExp(r'^(?:during|while|when|attaching|thrown) [a-z ()]{3,60}$').stringMatch('${details.context ?? ''}');
  final known = exception is FlutterError
      ? RegExp(r'^(setState\(\) (?:or markNeedsBuild\(\) )?called (?:during build|after dispose)|Looking up a deactivated widget|No Material widget found|No Directionality widget found|Incorrect use of ParentDataWidget|Vertical viewport was given unbounded height|RenderBox was not laid out|A [A-Za-z]+ was used after being disposed|Duplicate GlobalKey|Multiple widgets used the same GlobalKey|Unable to load asset|Multiple exceptions|Tried to|Each child must be laid out|The following|Cannot hit test|ScrollController not attached)')
          .firstMatch(exception.message.split('\n').first)
      : null;
  return 'screen error: ${exception.runtimeType}$library${known == null ? '' : ' (${known[1]})'}${doing == null ? '' : ' $doing'}${at == null ? '' : ' at ${at[1]}:${at[2]}'}';
}
