import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// Regression: PopScope(canPop:false) blocks imperative Navigator.pop(),
// and LeaveOnceGuard then swallowed the onPopInvoked retry = stuck detail.
// The fix lifts canPop before popping. This mirrors that pattern.
class _Detail extends StatefulWidget { const _Detail(); @override State<_Detail> createState()=>_S(); }
class _S extends State<_Detail> {
  bool _allowPop=false; bool _leaving=false;
  void _popOnce(){ if(_leaving) return; _leaving=true;
    if(!_allowPop) setState(()=>_allowPop=true);
    WidgetsBinding.instance.addPostFrameCallback((_){ if(mounted) Navigator.of(context).pop(); }); }
  @override Widget build(BuildContext context)=>PopScope(canPop:_allowPop,
    onPopInvokedWithResult:(didPop,_){ if(!didPop) _popOnce(); },
    child:Scaffold(appBar:AppBar(leading:IconButton(icon:const Icon(Icons.arrow_back),onPressed:_popOnce)),body:const Text('detail')));
}
void main(){
  Future<void> open(WidgetTester t) async { await t.pumpWidget(MaterialApp(home:Builder(builder:(c)=>Scaffold(body:ElevatedButton(onPressed:()=>Navigator.of(c).push(MaterialPageRoute(builder:(_)=>const _Detail())),child:const Text('open'))))));
    await t.tap(find.text('open')); await t.pumpAndSettle(); expect(find.text('detail'),findsOneWidget); }
  testWidgets('back arrow exits detail', (t) async { await open(t); await t.tap(find.byIcon(Icons.arrow_back)); await t.pumpAndSettle(); expect(find.text('open'),findsOneWidget); });
  testWidgets('system back exits detail', (t) async { await open(t); await t.binding.handlePopRoute(); await t.pumpAndSettle(); expect(find.text('open'),findsOneWidget); });
}
