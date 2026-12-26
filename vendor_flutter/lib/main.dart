import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:vibration/vibration.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:image_picker/image_picker.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

const green = Color(0xFF0E9F6E), darkGreen = Color(0xFF087B56), bg = Color(0xFFF7FAF8), panel = Color(0xFFFFFFFF);
const fallbackFood = 'https://images.unsplash.com/photo-1565299624946-b28f40a0ae38';
final naira = NumberFormat.currency(locale: 'en_NG', symbol: '₦', decimalDigits: 0);
final db = Supabase.instance.client;
final vendorNavigatorKey = GlobalKey<NavigatorState>();
final AudioPlayer _orderPlayer = AudioPlayer();
Uint8List _buildOrderAlertWav() {
  const rate=22050, seconds=2; final samples=rate*seconds; final b=ByteData(44+samples*2);
  void tag(int o,String s){for(var i=0;i<s.length;i++){b.setUint8(o+i,s.codeUnitAt(i));}}
  tag(0,'RIFF');b.setUint32(4,36+samples*2,Endian.little);tag(8,'WAVE');tag(12,'fmt ');b.setUint32(16,16,Endian.little);b.setUint16(20,1,Endian.little);b.setUint16(22,1,Endian.little);b.setUint32(24,rate,Endian.little);b.setUint32(28,rate*2,Endian.little);b.setUint16(32,2,Endian.little);b.setUint16(34,16,Endian.little);tag(36,'data');b.setUint32(40,samples*2,Endian.little);
  const notes=[880.0,1174.66,1396.91];for(var i=0;i<samples;i++){final t=i/rate;final beat=t%0.5;final env=beat<0.34?math.exp(-beat*7):0.0;final n=notes[((t/0.5).floor())%3];final wave=(math.sin(2*math.pi*n*t)+0.3*math.sin(4*math.pi*n*t))*env*0.42;b.setInt16(44+i*2,(wave*32767).round().clamp(-32768,32767).toInt(),Endian.little);}return b.buffer.asUint8List();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const url = String.fromEnvironment('SUPABASE_URL', defaultValue: 'https://glkutdkwbrjpiuqcmgwe.supabase.co');
  const key = String.fromEnvironment('SUPABASE_ANON_KEY');
  if (url.isEmpty || key.isEmpty) { runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Missing Supabase build configuration'))))); return; }
  try {
    await Supabase.initialize(url: url, anonKey: key);
  } catch (error, stackTrace) {
    debugPrint('Zenzora Vendor Supabase startup failed: $error');
    debugPrintStack(stackTrace: stackTrace);
    runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: bg,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Zenzora Vendor could not connect securely. Please check your connection and install the latest app.\\n\\n$error',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    ));
    return;
  }
  runApp(ChangeNotifierProvider(create: (_) => VendorState()..init(), child: const VendorApp()));
}

class VendorState extends ChangeNotifier {
  User? user = db.auth.currentUser;
  Map<String,dynamic>? store, wallet;
  List<Map<String,dynamic>> orders = [], menu = [], transactions = [], withdrawals = [];
  StreamSubscription? orderStream;
  final Map<String,Timer> timers = {};
  final Set<String> busyOrderIds = {};
  bool soundEnabled = true;
  bool busy = false;
  String? error;
  String get vendorId => store?['id']?.toString() ?? '';
  void init() {
    SharedPreferences.getInstance().then((p){soundEnabled=p.getBool('vendor_new_order_sound')??true;notifyListeners();}).catchError((error){debugPrint('Vendor preferences unavailable: $error');});
    db.auth.onAuthStateChange.listen((e) async {
      user = e.session?.user;
      if (user == null) { store = null; orders = []; menu = []; wallet = null; await orderStream?.cancel(); }
      else { await load(); }
      notifyListeners();
    });
    if (user != null) load();
  }
  Future<void> login(String email,String pass) async { await db.auth.signInWithPassword(email: email.trim(), password: pass); }
  Future<void> signup(String business,String owner,String phone,String email,String pass,String address,String category,String cac,XFile? photo) async {
    final r = await db.auth.signUp(email: email.trim(), password: pass, data: {'full_name':owner,'role':'vendor','business_name':business,'business_phone':phone,'business_address':address,'store_type':category,'cac_number':cac});
    final u = r.user; if (u == null) throw Exception('Could not create account');
    if (r.session == null) return; // Email confirmation is enabled: finish store creation after the first confirmed login.
    await db.from('profiles').upsert({'id':u.id,'role':'vendor','name':owner,'phone':phone});
    final created = await db.from('vendors').insert({'owner_id':u.id,'store_name':business,'address':address,'phone':phone,'store_type':category,'cac_number':cac,'is_open':true,'accepting_orders':true}).select('id').single();
    if (photo != null) { final path=created['id'].toString()+'/store-'+DateTime.now().millisecondsSinceEpoch.toString()+'.jpg'; await db.storage.from('vendor-menu-images').uploadBinary(path,await photo.readAsBytes(),fileOptions:const FileOptions(contentType:'image/jpeg',upsert:true)); final url=db.storage.from('vendor-menu-images').getPublicUrl(path); await db.from('vendors').update({'store_logo_url':url}).eq('id',created['id']); }
    await load();
  }
  Future<void> google() async { await db.auth.signInWithOAuth(OAuthProvider.google, redirectTo:'com.zenzora.vendor://login-callback/'); }
  Future<void> load() async {
    if (user == null) return;
    busy = true; error = null; notifyListeners();
    try {
      var row = await db.from('vendors').select().eq('owner_id',user!.id).maybeSingle();
      if (row == null && user!.userMetadata?['role'] == 'vendor' && user!.userMetadata?['business_name'] != null) {
        final m=user!.userMetadata!;
        await db.from('profiles').upsert({'id':user!.id,'role':'vendor','name':m['full_name']??'Vendor','phone':m['business_phone']??''});
        row=await db.from('vendors').insert({'owner_id':user!.id,'store_name':m['business_name'],'address':m['business_address']??'','phone':m['business_phone']??'','store_type':m['store_type']??'restaurant','cac_number':m['cac_number']??'','is_open':true,'accepting_orders':true}).select().single();
      }
      if (row == null) { store = null; error = 'No vendor store is linked to this login.'; }
      else {
        store = Map<String,dynamic>.from(row);
        await Future.wait([loadOrders(),loadMenu(),loadWallet()]);
        await orderStream?.cancel();
        orderStream = db.from('orders').stream(primaryKey:['id']).eq('vendor_id',vendorId).order('created_at').listen((rows) {
          final oldIds=orders.map((o)=>o['id'].toString()).toSet();
          final incoming=rows.where((o)=>o['status']=='new' && !oldIds.contains(o['id'].toString())).toList();
          orders = rows.map((e)=>Map<String,dynamic>.from(e)).toList(); armTimers();
          for(final order in incoming){unawaited(alertNewOrder(order));}
          notifyListeners();
        });
      }
    } catch(e) { error = e.toString(); }
    busy = false; notifyListeners();
  }
  Future<void> loadOrders() async { orders=(await db.from('orders').select().eq('vendor_id',vendorId).order('created_at',ascending:false).limit(100)).map((e)=>Map<String,dynamic>.from(e)).toList(); armTimers(); }
  Future<void> loadMenu() async { menu=(await db.from('menu_items').select().eq('vendor_id',vendorId).order('created_at',ascending:false)).map((e)=>Map<String,dynamic>.from(e)).toList(); }
  Future<void> loadWallet() async { wallet=await db.from('vendor_wallets').select().eq('vendor_id',vendorId).maybeSingle(); final results=await Future.wait([db.from('vendor_transactions').select().eq('vendor_id',vendorId).order('created_at',ascending:false).limit(50),db.from('withdrawal_requests').select().eq('role','vendor').eq('vendor_id',vendorId).order('created_at',ascending:false).limit(50)]); transactions=(results[0] as List).map((e)=>Map<String,dynamic>.from(e)).toList(); withdrawals=(results[1] as List).map((e)=>Map<String,dynamic>.from(e)).toList(); }
  void armTimers() {
    // Do not auto-reject an order: vendor must make the decision.
    for(final id in timers.keys.toList()) { if(!orders.any((o)=>o['id'].toString()==id && o['status']=='new')) timers.remove(id)?.cancel(); }
  }
  Future<void> _orderAction(String id,String action,{String? reason}) async {
    final decision = action.trim().toLowerCase();
    if (!const {'accept','reject','ready'}.contains(decision)) {
      throw ArgumentError.value(action, 'action', 'Use accept, reject, or ready.');
    }
    if (id.trim().isEmpty) throw ArgumentError('Order ID is missing.');
    if (!busyOrderIds.add(id)) return;
    notifyListeners();
    try {
      await db.rpc('vendor_decide_order', params: {
        'p_order_id': id,
        'p_decision': decision,
      });
      await loadOrders();
    } catch (error, stackTrace) {
      debugPrint('Vendor order action $decision failed for $id: $error');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    } finally {
      busyOrderIds.remove(id);
      notifyListeners();
    }
  }
  Future<void> accept(String id) async {
    timers.remove(id)?.cancel();
    await _orderAction(id, 'accept');
  }
  Future<void> reject(String id,{bool automatic=false}) async {
    timers.remove(id)?.cancel();
    await _orderAction(id, 'reject');
  }
  Future<void> ready(String id) async { await _orderAction(id,'ready'); }
  Future<void> setSoundEnabled(bool value) async { soundEnabled=value; final p=await SharedPreferences.getInstance(); await p.setBool('vendor_new_order_sound',value); notifyListeners(); }
  Future<void> _ringFor15Seconds() async {
    try { await _orderPlayer.setReleaseMode(ReleaseMode.loop); await _orderPlayer.play(BytesSource(_buildOrderAlertWav())); } catch (_) {}
    try { if(await Vibration.hasVibrator()) { await Vibration.vibrate(duration:15000); } else { HapticFeedback.heavyImpact(); } } catch (_) {}
    await Future.delayed(const Duration(seconds:15));
    try { await _orderPlayer.stop(); await Vibration.cancel(); } catch (_) {}
  }
  Future<void> alertNewOrder(Map<String,dynamic> order) async {
    final id=order['id'].toString();
    if(soundEnabled) unawaited(_ringFor15Seconds());
    final context=vendorNavigatorKey.currentContext;if(context==null||!context.mounted)return;
    final ref=(order['order_number']??id).toString();
    showDialog<void>(context:context,barrierDismissible:false,builder:(d)=>AlertDialog(title:const Text('NEW ORDER!'),content:Text('#Z-$ref\n${order['customer_name']??'Customer'}\n${naira.format(order['total']??0)}'),actions:[TextButton(onPressed:()async{try{await _orderPlayer.stop();await Vibration.cancel();}catch(_){} if(d.mounted)Navigator.pop(d);},child:const Text('Stop Sound')),TextButton(onPressed:()async{Navigator.pop(d);try{await reject(id);}catch(e){final c=vendorNavigatorKey.currentContext;if(c!=null)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text('Reject failed: $e')));}},child:const Text('Reject')),FilledButton(onPressed:()async{Navigator.pop(d);try{await _orderPlayer.stop();await Vibration.cancel();await accept(id);final c=vendorNavigatorKey.currentContext;if(c!=null)ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content:Text('Order Accepted')));}catch(e){final c=vendorNavigatorKey.currentContext;if(c!=null)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text('Accept failed: $e')));}},child:const Text('Accept'))]));
  }
  Future<List<Map<String,dynamic>>> searchOrders(String query) async {
    final q=query.trim();if(q.isEmpty)return orders;final safe=q.replaceAll(RegExp(r'[,()%]'),' ').trim();
    final local=orders.where((o){final items=o['items'] is List?(o['items'] as List).map((x)=>x is Map?(x['name']??x['title']??'').toString():'').join(' '):'';final hay='${o['order_number']} ${o['id']} ${o['customer_name']} $items'.toLowerCase();return hay.contains(q.toLowerCase());}).toList();
    if(safe.isEmpty)return local;final remote=await db.from('orders').select().eq('vendor_id',vendorId).or('order_number.ilike.%$safe%,customer_name.ilike.%$safe%').order('created_at',ascending:false).limit(100);
    final merged={for(final o in local)o['id'].toString():o};for(final o in remote){merged[o['id'].toString()]=Map<String,dynamic>.from(o);}return merged.values.toList();
  }
  Future<void> stock(Map<String,dynamic> item) async { await db.from('menu_items').update({'in_stock':item['in_stock']!=true}).eq('id',item['id']).eq('vendor_id',vendorId); await loadMenu(); notifyListeners(); }
  Future<void> saveFood({String? id,required String name,required String category,required String desc,required double price,XFile? photo}) async {
    String? image;
    if(photo!=null) { final path=vendorId+'/food-'+DateTime.now().millisecondsSinceEpoch.toString()+'.jpg'; await db.storage.from('vendor-menu-images').uploadBinary(path,await photo.readAsBytes(),fileOptions:const FileOptions(contentType:'image/jpeg',upsert:true)); image=db.storage.from('vendor-menu-images').getPublicUrl(path); }
    final data={'name':name,'category':category,'description':desc,'price':price,'product_type':'food','department':'food',if(image!=null)'image_url':image};
    if(id==null) { await db.from('menu_items').insert({...data,'in_stock':true,'vendor_id':vendorId}); } else { await db.from('menu_items').update(data).eq('id',id).eq('vendor_id',vendorId); }
    await loadMenu(); notifyListeners();
  }
  Future<void> deleteFood(String id) async { await db.from('menu_items').delete().eq('id',id).eq('vendor_id',vendorId); await loadMenu(); notifyListeners(); }
  Future<void> online(bool value) async { final previous=Map<String,dynamic>.from(store!); store={...store!,'is_open':value,'accepting_orders':value}; notifyListeners(); try { await db.from('vendors').update({'is_open':value,'accepting_orders':value}).eq('id',vendorId).eq('owner_id',user!.id); } catch(error) { store=previous; notifyListeners(); rethrow; } }
  Future<void> saveSettings(Map<String,dynamic> data) async { await db.from('vendors').update(data).eq('id',vendorId).eq('owner_id',user!.id); await load(); }
  Future<void> payout(double amount) async { await db.from('withdrawal_requests').insert({'role':'vendor','vendor_id':vendorId,'amount':amount,'bank_name':store?['bank_name'],'account_number':store?['account_number'],'account_name':store?['account_name']}); }
  @override void dispose(){ orderStream?.cancel(); for(final t in timers.values){t.cancel();} super.dispose(); }
}

final appRouter=GoRouter(navigatorKey:vendorNavigatorKey,routes:[GoRoute(path:'/',builder:(c,s)=>const Root())]);
class VendorApp extends StatelessWidget {
 const VendorApp({super.key});
 @override Widget build(BuildContext context)=>MaterialApp.router(title:'Zenzora Vendor',debugShowCheckedModeBanner:false,routerConfig:appRouter,
 theme:ThemeData.light(useMaterial3:true).copyWith(scaffoldBackgroundColor:bg,colorScheme:ColorScheme.fromSeed(seedColor:green,brightness:Brightness.light),textTheme:GoogleFonts.poppinsTextTheme(ThemeData.light().textTheme).apply(bodyColor:const Color(0xFF17251F),displayColor:const Color(0xFF17251F)),cardTheme:CardThemeData(color:panel,elevation:0,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(24),side:const BorderSide(color:Color(0xFFE7EEE9)))),appBarTheme:const AppBarTheme(backgroundColor:bg,foregroundColor:Color(0xFF17251F),elevation:0),inputDecorationTheme:InputDecorationTheme(filled:true,fillColor:const Color(0xFFF7FAF8),hintStyle:const TextStyle(color:Color(0xFF87948C)),labelStyle:const TextStyle(color:Color(0xFF64736A)),border:OutlineInputBorder(borderRadius:BorderRadius.all(Radius.circular(14)),borderSide:const BorderSide(color:Color(0xFFE2EAE4))),enabledBorder:OutlineInputBorder(borderRadius:BorderRadius.all(Radius.circular(14)),borderSide:const BorderSide(color:Color(0xFFE2EAE4))),focusedBorder:OutlineInputBorder(borderRadius:BorderRadius.all(Radius.circular(14)),borderSide:const BorderSide(color:green,width:1.5)))));
}
class Root extends StatelessWidget { const Root({super.key}); @override Widget build(BuildContext c){final s=c.watch<VendorState>(); if(s.user==null)return const AuthPage(); if(s.busy)return const Scaffold(body:Center(child:CircularProgressIndicator(color:green))); if(s.store==null)return const AuthPage(); return const Shell();}}

class AuthPage extends StatefulWidget { const AuthPage({super.key}); @override State<AuthPage> createState()=>_AuthPageState(); }
class _AuthPageState extends State<AuthPage>{
 final form=GlobalKey<FormState>(); final business=TextEditingController(),owner=TextEditingController(),phone=TextEditingController(),email=TextEditingController(),pass=TextEditingController(),address=TextEditingController(),cac=TextEditingController();
 bool signup=false,busy=false; String category='restaurant'; XFile? storePhoto;
 @override Widget build(BuildContext c)=>Scaffold(body:SafeArea(child:Center(child:SingleChildScrollView(padding:const EdgeInsets.all(22),child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:480),child:Form(key:form,child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
 const Icon(Icons.storefront,color:green,size:56),const SizedBox(height:12),const Text('Zenzora Vendor',textAlign:TextAlign.center,style:TextStyle(fontSize:27,fontWeight:FontWeight.bold)),const SizedBox(height:6),Text(signup?'Open your store on Zenzora':'Manage your store. Own your hustle.',textAlign:TextAlign.center,style:const TextStyle(color:Colors.black54)),const SizedBox(height:26),
 if(signup)...[field(business,'Business name'),field(owner,'Owner name'),field(phone,'Phone number'),field(cac,'CAC registration number'),field(address,'Business address'),OutlinedButton.icon(onPressed:()async{final p=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:82);if(p!=null)setState(()=>storePhoto=p);},icon:const Icon(Icons.photo),label:Text(storePhoto==null?'Upload store photo':'Store photo selected')),DropdownButtonFormField(value:category,decoration:const InputDecoration(labelText:'Business type'),items:const [DropdownMenuItem(value:'restaurant',child:Text('Restaurant')),DropdownMenuItem(value:'supermarket',child:Text('Supermarket')),DropdownMenuItem(value:'grocery',child:Text('Pharmacy / Grocery'))],onChanged:(v)=>setState(()=>category=v??'restaurant'))],
 field(email,'Email address',type:TextInputType.emailAddress),TextFormField(controller:pass,obscureText:true,decoration:const InputDecoration(labelText:'Password'),validator:(v)=>(v??'').length<6?'At least 6 characters':null),const SizedBox(height:18),
 FilledButton(style:FilledButton.styleFrom(backgroundColor:green,minimumSize:const Size.fromHeight(50)),onPressed:busy?null:()async{if(!form.currentState!.validate())return;setState(()=>busy=true);try{final s=c.read<VendorState>();if(signup){await s.signup(business.text,owner.text,phone.text,email.text,pass.text,address.text,category,cac.text,storePhoto);}else{await s.login(email.text,pass.text);}}catch(e){if(c.mounted)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text(e.toString())));}if(mounted)setState(()=>busy=false);},child:busy?const CircularProgressIndicator():Text(signup?'Create vendor account':'Log in')),
 TextButton(onPressed:()=>setState(()=>signup=!signup),child:Text(signup?'Already registered? Log in':'New vendor? Create your store')),
 OutlinedButton.icon(onPressed:()async{try{await c.read<VendorState>().google();}catch(e){if(c.mounted)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text(e.toString())));}},icon:const Icon(Icons.g_mobiledata,size:28),label:const Text('Continue with Google')),
 ])))))));
 Widget field(TextEditingController x,String label,{TextInputType type=TextInputType.text})=>Padding(padding:const EdgeInsets.only(bottom:11),child:TextFormField(controller:x,keyboardType:type,decoration:InputDecoration(labelText:label),validator:(v)=>(v??'').trim().isEmpty?'Required':null));
}

class Shell extends StatefulWidget{const Shell({super.key});@override State<Shell> createState()=>_ShellState();}
class _ShellState extends State<Shell>{
 int tab=0;DateTime? back;
 @override Widget build(BuildContext c){
  final s=c.watch<VendorState>();
  final pages=[HomePage(onNavigate:(v)=>setState(()=>tab=v)),const OrdersPage(),const MenuPage(),const ProfilePage()];
  final labels=['Home','Orders','Menu','Profile'];
  final icons=[Icons.home_outlined,Icons.receipt_long_outlined,Icons.restaurant_menu_outlined,Icons.person_outline];
  final activeIcons=[Icons.home,Icons.receipt_long,Icons.restaurant_menu,Icons.person];
  final hasNew=s.orders.any((o)=>o['status']=='new');
  return PopScope(canPop:false,onPopInvoked:(did){if(did)return;if(tab!=0){setState(()=>tab=0);return;}final now=DateTime.now();if(back==null||now.difference(back!)>const Duration(seconds:2)){back=now;ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content:Text('Press back again to exit Zenzora Vendor')));}else{SystemNavigator.pop();}},
   child:Scaffold(body:IndexedStack(index:tab,children:pages),
    bottomNavigationBar:SafeArea(top:false,child:Container(margin:const EdgeInsets.fromLTRB(14,4,14,9),padding:const EdgeInsets.symmetric(vertical:8,horizontal:6),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(23),border:Border.all(color:const Color(0xFFE7EEE9)),boxShadow:[BoxShadow(color:Colors.black.withOpacity(.07),blurRadius:24,offset:const Offset(0,7))]),child:Row(children:List.generate(4,(i){
     final selected=tab==i;
     return Expanded(child:InkWell(borderRadius:BorderRadius.circular(16),onTap:()=>setState(()=>tab=i),child:Container(padding:const EdgeInsets.symmetric(vertical:8),decoration:BoxDecoration(color:selected?green.withOpacity(.09):Colors.transparent,borderRadius:BorderRadius.circular(16)),child:Column(mainAxisSize:MainAxisSize.min,children:[
      Stack(clipBehavior:Clip.none,children:[Icon(selected?activeIcons[i]:icons[i],color:selected?green:const Color(0xFF87948C),size:22),if(i==1&&hasNew)const Positioned(right:-5,top:-3,child:DecoratedBox(decoration:BoxDecoration(color:Color(0xFFE5484D),shape:BoxShape.circle,border:Border.fromBorderSide(BorderSide(color:Colors.white,width:1.5))),child:SizedBox(width:9,height:9)))]),
      const SizedBox(height:4),Text(labels[i],style:TextStyle(fontSize:10,fontWeight:selected?FontWeight.w700:FontWeight.w500,color:selected?green:const Color(0xFF87948C)))
     ]))));
    })) ))));
 }
}

class HomePage extends StatelessWidget{
 const HomePage({super.key,required this.onNavigate});final ValueChanged<int> onNavigate;
 @override Widget build(BuildContext c){
  final s=c.watch<VendorState>();final v=s.store!;final now=DateTime.now();
  final today=s.orders.where((o){final d=DateTime.tryParse(o['created_at']?.toString()??'');return d!=null&&d.year==now.year&&d.month==now.month&&d.day==now.day;}).toList();
  final sales=today.where((o)=>o['status']!='cancelled').fold<double>(0,(a,o)=>a+(double.tryParse((o['vendor_net']??o['total']??0).toString())??0));
  final pending=today.where((o)=>o['status']=='new').length;
  final recent=List<Map<String,dynamic>>.from(s.orders)..sort((a,b)=>(DateTime.tryParse(b['created_at']?.toString()??'')??DateTime(2000)).compareTo(DateTime.tryParse(a['created_at']?.toString()??'')??DateTime(2000)));
  final hour=now.hour;final greeting=hour<12?'Good morning':hour<17?'Good afternoon':'Good evening';
  return RefreshIndicator(onRefresh:s.load,child:ListView(padding:const EdgeInsets.fromLTRB(17,18,17,28),children:[
   Row(children:[ClipRRect(borderRadius:BorderRadius.circular(15),child:Container(width:52,height:52,color:const Color(0xFFE8F7F0),child:(v['store_logo_url']??'').toString().startsWith('http')?CachedNetworkImage(imageUrl:v['store_logo_url'].toString(),fit:BoxFit.cover,errorWidget:(_,__,___)=>const Icon(Icons.storefront,color:green,size:26)):const Icon(Icons.storefront,color:green,size:26))),const SizedBox(width:11),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('$greeting,',style:const TextStyle(color:Color(0xFF718078),fontSize:12)),Text('${v['store_name']??'Your store'} 👋',maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Color(0xFF17251F),fontSize:21,fontWeight:FontWeight.w800))])),const SizedBox(width:8),InkWell(borderRadius:BorderRadius.circular(30),onTap:()async{try{await s.online(v['is_open']!=true);if(c.mounted)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text(s.store?['is_open']==true?'Your store is now open':'Your store is now closed')));}catch(e){if(c.mounted)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text('Could not update store status: $e')));}},child:Container(padding:const EdgeInsets.symmetric(horizontal:13,vertical:9),decoration:BoxDecoration(color:v['is_open']==true?const Color(0xFFE8F7F0):const Color(0xFFFFF0EF),borderRadius:BorderRadius.circular(30),border:Border.all(color:v['is_open']==true?const Color(0xFFB7E5CF):const Color(0xFFF2C8C4))),child:Row(children:[Icon(Icons.circle,size:8,color:v['is_open']==true?green:const Color(0xFFD94841)),const SizedBox(width:7),Text(v['is_open']==true?'Open':'Closed',style:TextStyle(fontSize:11,fontWeight:FontWeight.w800,color:v['is_open']==true?darkGreen:const Color(0xFFB42318)))])))]),
   const SizedBox(height:19),
   Container(padding:const EdgeInsets.fromLTRB(21,20,21,18),decoration:BoxDecoration(gradient:const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xFF087B56),Color(0xFF0E9F6E),Color(0xFF22B77F)]),borderRadius:BorderRadius.circular(25),boxShadow:[BoxShadow(color:green.withOpacity(.18),blurRadius:22,offset:const Offset(0,9))]),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text("TODAY'S SALES",style:TextStyle(color:Colors.white.withOpacity(.8),fontSize:10,fontWeight:FontWeight.w700,letterSpacing:1.2)),const SizedBox(height:7),Text(naira.format(sales),style:const TextStyle(color:Colors.white,fontSize:36,fontWeight:FontWeight.w900,letterSpacing:-1.2)),const SizedBox(height:17),Row(children:[Text("Today's Orders  ${today.length}",style:const TextStyle(color:Colors.white,fontSize:11,fontWeight:FontWeight.w600)),Container(width:4,height:4,margin:const EdgeInsets.symmetric(horizontal:12),decoration:BoxDecoration(color:Colors.white.withOpacity(.7),shape:BoxShape.circle)),Text('Pending  $pending',style:const TextStyle(color:Colors.white,fontSize:11,fontWeight:FontWeight.w600))]) ])),
   const SizedBox(height:13),
   Row(children:[Expanded(child:FilledButton.icon(style:FilledButton.styleFrom(backgroundColor:green,foregroundColor:Colors.white,minimumSize:const Size.fromHeight(53),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16))),onPressed:()=>Navigator.push(c,MaterialPageRoute(builder:(_)=>const FoodEditor())),icon:const Icon(Icons.add),label:const Text('Add Item',style:TextStyle(fontWeight:FontWeight.w700)))),const SizedBox(width:10),Expanded(child:OutlinedButton.icon(style:OutlinedButton.styleFrom(foregroundColor:darkGreen,side:const BorderSide(color:Color(0xFFBFD9CC)),minimumSize:const Size.fromHeight(53),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16))),onPressed:()=>onNavigate(1),icon:const Icon(Icons.receipt_long_outlined),label:const Text('View Orders',style:TextStyle(fontWeight:FontWeight.w700))))]),
   const SizedBox(height:23),Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[const Text('Recent Orders',style:TextStyle(fontSize:17,fontWeight:FontWeight.w800,color:Color(0xFF17251F))),TextButton(onPressed:()=>onNavigate(1),child:const Text('View all',style:TextStyle(color:green,fontWeight:FontWeight.w700)))]),
   if(recent.isEmpty)const Empty(icon:Icons.inbox_outlined,text:'No orders yet. Your new orders will appear here.') else ...recent.take(5).map((o)=>OrderCard(order:o,compact:true)),
   const SizedBox(height:20),const Text('Sales · last 7 days',style:TextStyle(fontSize:16,fontWeight:FontWeight.w800,color:Color(0xFF17251F))),const SizedBox(height:10),Container(padding:const EdgeInsets.all(13),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(20),border:Border.all(color:const Color(0xFFE7EEE9))),child:SizedBox(height:150,child:SalesGraph(orders:s.orders)))
  ]));
 }
}

class SalesGraph extends StatelessWidget{const SalesGraph({super.key,required this.orders});final List<Map<String,dynamic>> orders;@override Widget build(BuildContext c){final now=DateTime.now();final vals=List.generate(7,(i){final d=DateTime(now.year,now.month,now.day).subtract(Duration(days:6-i));return orders.where((o){final x=DateTime.tryParse(o['created_at']?.toString()??'');return x!=null&&x.year==d.year&&x.month==d.month&&x.day==d.day&&o['status']!='cancelled';}).fold<double>(0,(a,o)=>a+(double.tryParse((o['vendor_net']??o['total']??0).toString())??0));});final max=vals.fold<double>(1,(a,b)=>a>b?a:b);return BarChart(BarChartData(maxY:max*1.2,borderData:FlBorderData(show:false),gridData:const FlGridData(show:false),titlesData:FlTitlesData(leftTitles:const AxisTitles(sideTitles:SideTitles(showTitles:false)),topTitles:const AxisTitles(sideTitles:SideTitles(showTitles:false)),rightTitles:const AxisTitles(sideTitles:SideTitles(showTitles:false)),bottomTitles:AxisTitles(sideTitles:SideTitles(showTitles:true,getTitlesWidget:(v,m)=>Padding(padding:const EdgeInsets.only(top:6),child:Text(DateFormat('E').format(now.subtract(Duration(days:6-v.toInt()))),style:const TextStyle(fontSize:10,color:Colors.black45)))))),barGroups:vals.asMap().entries.map((e)=>BarChartGroupData(x:e.key,barRods:[BarChartRodData(toY:e.value,color:green,width:14,borderRadius:BorderRadius.circular(4))])).toList()));}}

class OrdersPage extends StatefulWidget {
 const OrdersPage({super.key});
 @override State<OrdersPage> createState()=>_OrdersPageState();
}
class _OrdersPageState extends State<OrdersPage> {
 final search=TextEditingController();
 Timer? debounce;
 String query='';
 String filter='All';
 List<Map<String,dynamic>>? remote;
 final groups=<String,List<String>>{
  'All':[],
  'New':['new'],
  'Preparing':['preparing'],
  'Ready':['ready_for_pickup','ready_for_rider','rider_accepted','arrived_pickup','arrived_at_vendor','accepted'],
  'Completed':['picked_up','delivered']
 };
 @override void dispose(){search.dispose();debounce?.cancel();super.dispose();}
 void changed(String value){
  query=value;debounce?.cancel();
  if(value.trim().isEmpty){setState(()=>remote=null);return;}
  debounce=Timer(const Duration(milliseconds:300),()async{
   try{final result=await context.read<VendorState>().searchOrders(value);if(mounted&&query==value)setState(()=>remote=result);}
   catch(_){if(mounted)setState(()=>remote=null);}
  });
  setState((){});
 }
 int countFor(String name,List<Map<String,dynamic>> orders){
  final states=groups[name]??[];
  if(name=='All')return orders.length;
  return orders.where((o)=>states.contains(o['status']?.toString())).length;
 }
 @override Widget build(BuildContext context){
  final state=context.watch<VendorState>();
  final source=query.trim().isEmpty?state.orders:(remote??state.orders);
  final statuses=groups[filter]??[];
  final list=source.where((o)=>filter=='All'||statuses.contains(o['status']?.toString())).toList()
   ..sort((a,b)=>(DateTime.tryParse(b['created_at']?.toString()??'')??DateTime(2000)).compareTo(DateTime.tryParse(a['created_at']?.toString()??'')??DateTime(2000)));
  return Scaffold(
   appBar:AppBar(title:const Text('Orders',style:TextStyle(fontWeight:FontWeight.w800))),
   body:Column(children:[
    Padding(padding:const EdgeInsets.fromLTRB(16,4,16,13),child:TextField(controller:search,onChanged:changed,decoration:InputDecoration(prefixIcon:const Icon(Icons.search,color:green),hintText:'Search order or customer',suffixIcon:query.isEmpty?null:IconButton(onPressed:(){search.clear();changed('');},icon:const Icon(Icons.close))))),
    SizedBox(height:43,child:ListView(scrollDirection:Axis.horizontal,padding:const EdgeInsets.symmetric(horizontal:14),children:groups.keys.map((name){
     final selected=filter==name;
     return Padding(padding:const EdgeInsets.only(right:7),child:InkWell(borderRadius:BorderRadius.circular(30),onTap:()=>setState(()=>filter=name),child:Container(padding:const EdgeInsets.symmetric(horizontal:13,vertical:9),decoration:BoxDecoration(color:selected?const Color(0xFFE8F7F0):Colors.white,borderRadius:BorderRadius.circular(30),border:Border.all(color:selected?const Color(0xFFB7E5CF):const Color(0xFFE2EAE4))),child:Row(children:[
      Text(name,style:TextStyle(fontSize:11,fontWeight:FontWeight.w700,color:selected?darkGreen:const Color(0xFF718078))),
      const SizedBox(width:6),
      Container(padding:const EdgeInsets.symmetric(horizontal:6,vertical:2),decoration:BoxDecoration(color:selected?green:const Color(0xFFF0F4F1),borderRadius:BorderRadius.circular(20)),child:Text(countFor(name,state.orders).toString(),style:TextStyle(fontSize:9,fontWeight:FontWeight.w800,color:selected?Colors.white:const Color(0xFF718078))))
     ]))));
    }).toList())),
    const SizedBox(height:8),
    Expanded(child:list.isEmpty?Empty(icon:Icons.receipt_long,text:query.isEmpty?'No orders in $filter yet.':'No order found for "$query".'):RefreshIndicator(onRefresh:state.loadOrders,child:ListView(padding:const EdgeInsets.fromLTRB(14,5,14,22),children:list.map((o)=>OrderCard(order:o)).toList())))
   ])
  );
 }
}

Future<void> showMissingItems(BuildContext context,Map<String,dynamic> order) async {
 final state=context.read<VendorState>();
 final raw=order['items'];
 if(raw is! List||raw.isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('This order has no item details.')));return;}
 final items=raw.whereType<Map>().map((x)=>Map<String,dynamic>.from(x)).toList();
 final eligible=items.where((x)=>(x['id']??x['menu_item_id'])!=null).toList();
 if(eligible.isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('These order items cannot be matched to menu records.')));return;}
 final selected=<String>{};final replacements=<String,String>{};String reason='Out of stock';
 await showDialog<void>(context:context,builder:(dialogContext)=>StatefulBuilder(builder:(dialogContext,setDialogState){
  double unitPrice(Map<String,dynamic> item){
   final q=(item['quantity']??item['qty']??1) as num;final p=item['unit_price']??item['price'];
   if(p!=null)return double.tryParse(p.toString())??0;
   return q==0?0:(double.tryParse(item['line_total']?.toString()??'0')??0)/q;
  }
  return AlertDialog(backgroundColor:Colors.white,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(24)),title:const Text('Report unavailable item',style:TextStyle(fontWeight:FontWeight.w800)),content:SizedBox(width:420,child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
   const Text('Select unavailable items. The customer chooses whether to continue with the remaining order or cancel.',style:TextStyle(fontSize:12,color:Colors.black54)),const SizedBox(height:12),
   ...eligible.map((item){
    final id=(item['id']??item['menu_item_id']).toString();final qty=(item['quantity']??item['qty']??1).toString();
    final matching=state.menu.where((m)=>m['id'].toString()!=id&&m['in_stock']==true&&(double.tryParse(m['price']?.toString()??'0')??-1)==unitPrice(item)).toList();
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
     CheckboxListTile(contentPadding:EdgeInsets.zero,dense:true,value:selected.contains(id),activeColor:green,title:Text((item['name']??item['item_name']??'Item').toString(),style:const TextStyle(fontWeight:FontWeight.w700)),subtitle:Text('Quantity: '+qty,style:const TextStyle(fontSize:11,color:Colors.black54)),onChanged:(v)=>setDialogState((){if(v==true){selected.add(id);}else{selected.remove(id);replacements.remove(id);}})),
     if(selected.contains(id))Padding(padding:const EdgeInsets.only(left:12,bottom:10),child:DropdownButtonFormField<String>(value:replacements[id],decoration:const InputDecoration(labelText:'Replacement (optional)',isDense:true),items:matching.map((m)=>DropdownMenuItem(value:m['id'].toString(),child:Text(m['name'].toString(),overflow:TextOverflow.ellipsis))).toList(),onChanged:(v)=>setDialogState((){if(v==null){replacements.remove(id);}else{replacements[id]=v;}}),hint:Text(matching.isEmpty?'No same-price replacement':'Choose replacement or refund'))),
     const Divider(height:1,color:Color(0xFFE7EEE9))
    ]);
   }),
   const SizedBox(height:12),
   DropdownButtonFormField<String>(value:reason,decoration:const InputDecoration(labelText:'Reason',isDense:true),items:const [DropdownMenuItem(value:'Out of stock',child:Text('Out of stock')),DropdownMenuItem(value:'Supplier unavailable',child:Text('Supplier unavailable')),DropdownMenuItem(value:'Quality issue',child:Text('Quality issue'))],onChanged:(v)=>setDialogState(()=>reason=v??'Out of stock'))
  ]))),actions:[
   TextButton(onPressed:()=>Navigator.pop(dialogContext),child:const Text('Cancel')),
   FilledButton(style:FilledButton.styleFrom(backgroundColor:green),onPressed:selected.isEmpty?null:()async{
    try{
     final missing=eligible.where((item)=>selected.contains((item['id']??item['menu_item_id']).toString())).map((item)=>{'item_id':(item['id']??item['menu_item_id']).toString(),'quantity':(item['quantity']??item['qty']??1)}).toList();
     final options=replacements.entries.map((e)=>{'item_id':e.key,'replacement_menu_item_id':e.value}).toList();
     await db.rpc('vendor_submit_order_change_request',params:{'p_order_id':order['id'],'p_missing_items':missing,'p_reason':reason,'p_replacement_options':options});
     await state.loadOrders();
     if(dialogContext.mounted)Navigator.pop(dialogContext);
     if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Item change request sent to the customer.')));
    }catch(e){if(dialogContext.mounted)ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(content:Text('Could not submit item change: $e')));}
   },child:const Text('Send to customer'))
  ]);
 }));
}

Future<void> showOrderDetails(BuildContext context,Map<String,dynamic> order) async {
 final items=order['items'] is List?(order['items'] as List):const [];
 final phone=(order['customer_phone']??order['phone']??'').toString().trim();
 final total=double.tryParse((order['total']??0).toString())??0;
 final delivery=double.tryParse((order['delivery_fee']??0).toString())??0;
 await showModalBottomSheet<void>(context:context,isScrollControlled:true,backgroundColor:Colors.transparent,builder:(sheetContext)=>SafeArea(child:Container(
  constraints:BoxConstraints(maxHeight:MediaQuery.of(sheetContext).size.height*.88),
  decoration:const BoxDecoration(color:Colors.white,borderRadius:BorderRadius.vertical(top:Radius.circular(24))),
  child:ListView(padding:const EdgeInsets.fromLTRB(20,12,20,28),children:[
   Center(child:Container(width:42,height:4,decoration:BoxDecoration(color:const Color(0xFFDCE5DF),borderRadius:BorderRadius.circular(4)))),
   const SizedBox(height:18),
   Text('Order #${(order['order_number']??order['id']??'').toString()}',style:const TextStyle(fontSize:18,fontWeight:FontWeight.w900)),
   const SizedBox(height:6),
   Text('Status: ${(order['status']??'').toString().replaceAll('_',' ').toUpperCase()}',style:const TextStyle(color:darkGreen,fontWeight:FontWeight.w700)),
   const Divider(height:24),
   const Text('CUSTOMER',style:TextStyle(fontSize:11,color:Colors.black54,fontWeight:FontWeight.w800)),
   const SizedBox(height:8),
   Text((order['customer_name']??'Customer').toString(),style:const TextStyle(fontWeight:FontWeight.w700)),
   if(phone.isNotEmpty)ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.phone,color:green),title:Text(phone),trailing:IconButton(icon:const Icon(Icons.call,color:green),onPressed:()=>launchUrl(Uri(scheme:'tel',path:phone)))),
   const SizedBox(height:8),
   const Text('DELIVERY',style:TextStyle(fontSize:11,color:Colors.black54,fontWeight:FontWeight.w800)),
   const SizedBox(height:6),
   Text((order['delivery_address']??'Address not provided').toString()),
   if((order['notes']??'').toString().trim().isNotEmpty)Padding(padding:const EdgeInsets.only(top:8),child:Text('Customer note: ${order['notes']}')),
   const Divider(height:24),
   const Text('ORDER ITEMS',style:TextStyle(fontSize:11,color:Colors.black54,fontWeight:FontWeight.w800)),
   const SizedBox(height:8),
   ...items.map((raw){final item=raw is Map?raw:{};final qty=(item['quantity']??item['qty']??1).toString();final label=(item['name']??item['item_name']??item['title']??'Item').toString();final price=double.tryParse((item['line_total']??item['total']??item['price']??0).toString())??0;return ListTile(contentPadding:EdgeInsets.zero,title:Text('$qty × $label'),trailing:Text(naira.format(price),style:const TextStyle(fontWeight:FontWeight.w700)));}),
   const Divider(height:18),
   _detailRow('Delivery fee',naira.format(delivery)),
   _detailRow('Order total',naira.format(total),strong:true),
   _detailRow('Payment', '${(order['payment_status']??'Not available').toString()}'),
   _detailRow('Payment method','${(order['customer_payment_method']??order['payment_method']??'Not available').toString()}'),
   const SizedBox(height:12),
   FilledButton(onPressed:()=>Navigator.pop(sheetContext),style:FilledButton.styleFrom(backgroundColor:green),child:const Text('Close details'))
  ])
 )));
}
Widget _detailRow(String label,String value,{bool strong=false})=>Padding(padding:const EdgeInsets.symmetric(vertical:5),child:Row(children:[Expanded(child:Text(label,style:TextStyle(color:strong?Colors.black:Colors.black54,fontWeight:strong?FontWeight.w800:FontWeight.w500))),Text(value,style:TextStyle(color:strong?green:Colors.black87,fontWeight:strong?FontWeight.w900:FontWeight.w600))]));


Future<void> showOrderChat(BuildContext context,Map<String,dynamic> order) async {
 final orderId=(order['id']??'').toString(), vendorId=(order['vendor_id']??'').toString(), customerId=(order['customer_id']??'').toString();
 if(orderId.isEmpty||vendorId.isEmpty||customerId.isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Chat is unavailable because this order has no linked customer account.')));return;}
 await showModalBottomSheet<void>(context:context,isScrollControlled:true,useSafeArea:true,backgroundColor:Colors.transparent,builder:(ctx)=>OrderChatSheet(order:order));
}
class OrderChatSheet extends StatefulWidget {
 const OrderChatSheet({super.key,required this.order});
 final Map<String,dynamic> order;
 @override State<OrderChatSheet> createState()=>_OrderChatSheetState();
}
class _OrderChatSheetState extends State<OrderChatSheet> {
 final controller=TextEditingController();
 bool sending=false;
 bool get closed=>const {'delivered','cancelled','completed'}.contains(widget.order['status']?.toString().toLowerCase());
 @override void dispose(){controller.dispose();super.dispose();}
 Future<void> send() async {
  final msg=controller.text.trim(); if(msg.isEmpty||sending||closed)return;
  final orderId=widget.order['id'].toString();
  setState(()=>sending=true);
  try {
   await db.from('order_chat_messages').insert({'order_id':orderId,'vendor_id':widget.order['vendor_id'],'customer_id':widget.order['customer_id'],'sender_id':db.auth.currentUser!.id,'sender_role':'vendor','message':msg});
   if(mounted)controller.clear();
  } catch(e) {
   if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Message not sent: $e')));
  } finally {if(mounted)setState(()=>sending=false);}
 }
 @override Widget build(BuildContext context) {
  final orderId=widget.order['id'].toString();
  return AnimatedPadding(
   duration:const Duration(milliseconds:180),
   padding:EdgeInsets.only(bottom:MediaQuery.of(context).viewInsets.bottom),
   child:FractionallySizedBox(heightFactor:.82,child:Material(
    color:Colors.white,borderRadius:const BorderRadius.vertical(top:Radius.circular(24)),
    child:Column(children:[
     Padding(padding:const EdgeInsets.fromLTRB(16,15,16,12),child:Row(children:[
      const Icon(Icons.chat_bubble_outline,color:green),const SizedBox(width:9),
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
       const Text('Customer chat',style:TextStyle(fontSize:17,fontWeight:FontWeight.w800)),
       Text('Order #${widget.order['order_number']??orderId.substring(0,8)} · Private conversation',style:const TextStyle(fontSize:11,color:Colors.black54))
      ])),
      if(closed)const Chip(label:Text('Closed',style:TextStyle(fontSize:10)),backgroundColor:Color(0xFFF0F2F0))
     ])),
     const Divider(height:1),
     Expanded(child:StreamBuilder<List<Map<String,dynamic>>>(
      stream:db.from('order_chat_messages').stream(primaryKey:['id']).eq('order_id',orderId).order('created_at'),
      builder:(context,snapshot){
       if(snapshot.hasError)return Center(child:Text('Chat error: ${snapshot.error}'));
       if(!snapshot.hasData)return const Center(child:CircularProgressIndicator(color:green));
       final rows=snapshot.data!;
       if(rows.isEmpty)return const Center(child:Text('No messages yet. Start the conversation.'));
       return ListView.builder(reverse:false,padding:const EdgeInsets.all(14),itemCount:rows.length,itemBuilder:(context,i){
        final m=rows[i];final mine=m['sender_role']=='vendor';
        return Align(alignment:mine?Alignment.centerRight:Alignment.centerLeft,child:Container(
         constraints:const BoxConstraints(maxWidth:290),margin:const EdgeInsets.only(bottom:8),padding:const EdgeInsets.all(11),
         decoration:BoxDecoration(color:mine?const Color(0xFFE8F7F0):const Color(0xFFF1F3F2),borderRadius:BorderRadius.circular(14)),
         child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(m['message']?.toString()??'',style:const TextStyle(fontSize:13)),
          Text(DateFormat('h:mm a').format(DateTime.tryParse(m['created_at']?.toString()??'')?.toLocal()??DateTime.now()),style:const TextStyle(fontSize:9,color:Colors.black45))
         ])
        ));
       });
      }
     )),
     if(closed)const SafeArea(top:false,child:Padding(padding:EdgeInsets.all(14),child:Text('This order is completed. The conversation is closed. Contact Zenzora Support if you need help with this order.',textAlign:TextAlign.center,style:TextStyle(fontSize:12,color:Colors.black54))))
     else SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(12,8,12,12),child:Row(children:[
      Expanded(child:TextField(controller:controller,minLines:1,maxLines:4,textInputAction:TextInputAction.newline,decoration:const InputDecoration(hintText:'Message customer...',border:OutlineInputBorder(),contentPadding:EdgeInsets.symmetric(horizontal:13,vertical:11)))),
      const SizedBox(width:8),
      IconButton.filled(onPressed:sending?null:send,icon:sending?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.send),style:IconButton.styleFrom(backgroundColor:green,foregroundColor:Colors.white))
     ])))
    ])
   ))
  );
 }
}
Future<void> cancelVendorOrder(BuildContext context,Map<String,dynamic> order) async {
 final reason=TextEditingController(text:'Vendor cannot fulfil order');
 final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Cancel this order?'),content:Column(mainAxisSize:MainAxisSize.min,children:[const Text('The order will be cancelled. If the customer paid online, a refund request will be submitted for processing.'),const SizedBox(height:12),TextField(controller:reason,decoration:const InputDecoration(labelText:'Reason'))]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Keep order')),FilledButton(style:FilledButton.styleFrom(backgroundColor:Colors.red),onPressed:()=>Navigator.pop(ctx,true),child:const Text('Cancel order'))]));
 if(ok!=true)return;
 try{await db.rpc('vendor_cancel_order',params:{'p_order_id':order['id'],'p_reason':reason.text.trim()});if(context.mounted){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Order cancelled. Refund request submitted where payment was received.')));}}
 catch(e){if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Could not cancel order: $e')));}
 reason.dispose();
}
Future<void> requestItemRefund(BuildContext context,Map<String,dynamic> order) async {
 final items=order['items'] is List?(order['items'] as List).whereType<Map>().toList():<Map>[];
 if(items.isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('No item details available for refund.')));return;}
 String selected=(items.first['id']??items.first['menu_item_id']??items.first['name']??'').toString();
 final qty=TextEditingController(text:'1'), reason=TextEditingController(text:'Item missing or unavailable');
 final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('Refund an item'),content:Column(mainAxisSize:MainAxisSize.min,children:[DropdownButtonFormField<String>(value:selected,items:items.map((item){final id=(item['id']??item['menu_item_id']??item['name']??'').toString();return DropdownMenuItem(value:id,child:Text((item['name']??item['title']??'Item').toString(),overflow:TextOverflow.ellipsis));}).toList(),onChanged:(v){if(v!=null)selected=v;}),TextField(controller:qty,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Quantity')),TextField(controller:reason,decoration:const InputDecoration(labelText:'Reason'))]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Submit refund'))]));
 if(ok==true){try{final response=await db.functions.invoke('vendor-item-refund',body:{'order_id':order['id'],'vendor_id':order['vendor_id'],'item_id':selected,'quantity':int.tryParse(qty.text.trim())??0,'reason':reason.text.trim(),'idempotency_key':'vendor-item-refund-${order['id']}-${selected}-${DateTime.now().microsecondsSinceEpoch}'});if(response.status>=400)throw Exception((response.data is Map?response.data['error']:null)??'Refund could not be processed.');if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Refund submitted to Paystack. Its status will update when Paystack confirms it.')));}catch(e){if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Refund request failed: $e')));}}
 qty.dispose();reason.dispose();
}

class OrderCard extends StatefulWidget {
 const OrderCard({super.key,required this.order,this.compact=false});
 final Map<String,dynamic> order;final bool compact;
 @override State<OrderCard> createState()=>_OrderCardState();
}
class _OrderCardState extends State<OrderCard>{
 bool busy=false;
 String get status=>widget.order['status']?.toString()??'new';
 String get orderRef=>(widget.order['order_number']??widget.order['id']?.toString().substring(0,8)??'').toString();
 Future<void> callCustomer()async{
  final phone=(widget.order['customer_phone']??widget.order['phone']??'').toString().trim();
  if(phone.isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Customer phone number is unavailable.')));return;}
  if(!await launchUrl(Uri(scheme:'tel',path:phone))&&mounted){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Could not open the phone dialler.')));}
 }
 Future<void> pickupCode()async{
  try{
   final code=await db.rpc('vendor_get_order_pickup_code',params:{'p_order_id':widget.order['id']});
   if(!mounted)return;
   showDialog<void>(context:context,builder:(d)=>AlertDialog(backgroundColor:Colors.white,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(24)),title:const Text('Rider pickup code'),content:Column(mainAxisSize:MainAxisSize.min,children:[const Text('Share this code with the assigned rider at handover.'),const SizedBox(height:16),Container(width:double.infinity,padding:const EdgeInsets.all(18),decoration:BoxDecoration(color:const Color(0xFFE8F7F0),borderRadius:BorderRadius.circular(16)),child:Text(code.toString(),textAlign:TextAlign.center,style:const TextStyle(color:darkGreen,fontSize:32,fontWeight:FontWeight.w900,letterSpacing:8))),const SizedBox(height:8),const Text('Keep this code private until handover.',style:TextStyle(fontSize:11,color:Colors.black54))]),actions:[TextButton(onPressed:()=>Navigator.pop(d),child:const Text('Close'))]));
  }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Pickup code unavailable: $e')));}
 }
 Future<void> action(Future<void> Function() fn,String success)async{
  if(busy)return;setState(()=>busy=true);
  try{await fn();if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(success)));}
  catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Action failed: $e')));}
  finally{if(mounted)setState(()=>busy=false);}
 }
 @override Widget build(BuildContext context){
  final order=widget.order;final state=context.watch<VendorState>();final items=order['items'] is List?order['items'] as List:[];
  final created=DateTime.tryParse(order['created_at']?.toString()??'');final total=double.tryParse((order['total']??0).toString())??0;
  final ready=['ready_for_pickup','ready_for_rider','rider_accepted','arrived_pickup','arrived_at_vendor','accepted'].contains(status);
  final canChange=!['cancelled','delivered','picked_up','on_the_way','arrived_at_customer'].contains(status);
  final statusColor=status=='new'?const Color(0xFFB7791F):status=='cancelled'?const Color(0xFFB42318):status=='delivered'||status=='picked_up'?green:darkGreen;
  return Container(margin:EdgeInsets.only(bottom:widget.compact?10:12),padding:EdgeInsets.all(widget.compact?13:15),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(20),border:Border.all(color:status=='new'?const Color(0xFFB7E5CF):const Color(0xFFE7EEE9)),boxShadow:[BoxShadow(color:Colors.black.withOpacity(.025),blurRadius:12,offset:const Offset(0,4))]),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
   Row(children:[Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('#Z-'+orderRef,style:const TextStyle(fontWeight:FontWeight.w800,fontSize:13,color:Color(0xFF17251F))),if(created!=null)Text(DateFormat('d MMM · h:mm a').format(created),style:const TextStyle(color:Color(0xFF87948C),fontSize:10))])),Container(padding:const EdgeInsets.symmetric(horizontal:10,vertical:6),decoration:BoxDecoration(color:statusColor.withOpacity(.09),borderRadius:BorderRadius.circular(20)),child:Text(status.replaceAll('_',' ').toUpperCase(),style:TextStyle(color:statusColor,fontSize:9,fontWeight:FontWeight.w800)))]),
   const SizedBox(height:9),Row(children:[Expanded(child:Text(order['customer_name']?.toString()??'Customer',maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontWeight:FontWeight.w700,fontSize:12,color:Color(0xFF17251F)))),InkWell(onTap:callCustomer,borderRadius:BorderRadius.circular(30),child:Container(width:32,height:32,decoration:const BoxDecoration(color:Color(0xFFE8F7F0),shape:BoxShape.circle),child:const Icon(Icons.call,color:darkGreen,size:16)))]),
   if(items.isNotEmpty)...[
    const SizedBox(height:9),
    ...items.take(2).map((raw){final item=raw is Map?raw:{};final image=(item['image_url']??item['image']??'').toString();final qty=(item['quantity']??item['qty']??1).toString();final itemName=(item['name']??item['title']??'Item').toString();return Padding(padding:const EdgeInsets.only(bottom:6),child:Row(children:[ClipRRect(borderRadius:BorderRadius.circular(8),child:Container(width:36,height:36,color:const Color(0xFFF0F4F1),child:image.startsWith('http')?CachedNetworkImage(imageUrl:image,fit:BoxFit.cover,errorWidget:(_,__,___)=>const Icon(Icons.restaurant,color:green,size:17)):const Icon(Icons.restaurant,color:green,size:17))),const SizedBox(width:9),Expanded(child:Text(qty+' × '+itemName,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:11,color:Color(0xFF526158))))]));}),
    if(items.length>2)Padding(padding:const EdgeInsets.only(left:45),child:Text('+'+(items.length-2).toString()+' more',style:const TextStyle(fontSize:10,color:green,fontWeight:FontWeight.w700)))
   ],
   if(order['delivery_address']!=null&&!widget.compact)Padding(padding:const EdgeInsets.only(top:7),child:Text(order['delivery_address'].toString(),maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Color(0xFF87948C),fontSize:10))),
   const Divider(height:18,color:Color(0xFFEEF2EF)),
   Row(children:[const Text('Total',style:TextStyle(fontSize:11,color:Color(0xFF718078))),const Spacer(),Text(naira.format(total),style:const TextStyle(fontSize:16,fontWeight:FontWeight.w900,color:green))]),
   if(status=='new')Padding(padding:const EdgeInsets.only(top:10),child:Row(children:[Expanded(child:OutlinedButton(onPressed:busy||state.busyOrderIds.contains(order['id'].toString())?null:()=>action(()=>state.reject(order['id'].toString()),'Order rejected'),child:const Text('Reject'))),const SizedBox(width:8),Expanded(child:FilledButton(style:FilledButton.styleFrom(backgroundColor:green),onPressed:busy||state.busyOrderIds.contains(order['id'].toString())?null:()=>action(()=>state.accept(order['id'].toString()),'Order accepted'),child:busy?const SizedBox(width:16,height:16,child:CircularProgressIndicator(strokeWidth:2,color:Colors.white)):const Text('Accept')))]))
   else if(status=='preparing')Padding(padding:const EdgeInsets.only(top:10),child:SizedBox(width:double.infinity,child:FilledButton(style:FilledButton.styleFrom(backgroundColor:green),onPressed:busy||state.busyOrderIds.contains(order['id'].toString())?null:()=>action(()=>state.ready(order['id'].toString()),'Order marked ready'),child:const Text('Mark Ready for Pickup')))),
   if(ready)Padding(padding:const EdgeInsets.only(top:9),child:SizedBox(width:double.infinity,child:FilledButton.icon(style:FilledButton.styleFrom(backgroundColor:const Color(0xFFE8F7F0),foregroundColor:darkGreen),onPressed:pickupCode,icon:const Icon(Icons.qr_code_2),label:const Text('Show Pickup Code')))),
   Wrap(spacing:10,runSpacing:0,children:[TextButton.icon(onPressed:()=>showOrderDetails(context,order),style:TextButton.styleFrom(foregroundColor:darkGreen,padding:const EdgeInsets.symmetric(horizontal:2)),icon:const Icon(Icons.receipt_long_outlined,size:16),label:const Text('Order details',style:TextStyle(fontSize:11,fontWeight:FontWeight.w700))),if(!['delivered','completed','cancelled'].contains(status))TextButton.icon(onPressed:()=>showOrderChat(context,order),style:TextButton.styleFrom(foregroundColor:darkGreen,padding:const EdgeInsets.symmetric(horizontal:2)),icon:const Icon(Icons.chat_bubble_outline,size:16),label:const Text('Chat',style:TextStyle(fontSize:11,fontWeight:FontWeight.w700))),if(status=='new'||status=='preparing')TextButton.icon(onPressed:()=>cancelVendorOrder(context,order),style:TextButton.styleFrom(foregroundColor:Colors.red,padding:const EdgeInsets.symmetric(horizontal:2)),icon:const Icon(Icons.cancel_outlined,size:16),label:const Text('Cancel order',style:TextStyle(fontSize:11,fontWeight:FontWeight.w700))),if(status=='delivered'||status=='completed')TextButton.icon(onPressed:()=>requestItemRefund(context,order),style:TextButton.styleFrom(foregroundColor:Colors.red,padding:const EdgeInsets.symmetric(horizontal:2)),icon:const Icon(Icons.currency_exchange,size:16),label:const Text('Refund item',style:TextStyle(fontSize:11,fontWeight:FontWeight.w700))),if(canChange)TextButton.icon(onPressed:()=>showMissingItems(context,order),style:TextButton.styleFrom(foregroundColor:const Color(0xFFD94841),padding:const EdgeInsets.symmetric(horizontal:2)),icon:const Icon(Icons.report_gmailerrorred_outlined,size:16),label:const Text('Report unavailable item',style:TextStyle(fontSize:11,fontWeight:FontWeight.w700)))])
  ]));
 }
}

class MenuPage extends StatefulWidget {
 const MenuPage({super.key});
 @override State<MenuPage> createState()=>_MenuPageState();
}
class _MenuPageState extends State<MenuPage>{
 String query='';
 @override Widget build(BuildContext context){
  final state=context.watch<VendorState>();
  final items=state.menu.where((x)=>(x['name']??'').toString().toLowerCase().contains(query.toLowerCase())).toList();
  return Scaffold(appBar:AppBar(title:const Text('Menu',style:TextStyle(fontWeight:FontWeight.w800))),body:Column(children:[
   Padding(padding:const EdgeInsets.fromLTRB(15,4,15,10),child:TextField(onChanged:(v)=>setState(()=>query=v),decoration:const InputDecoration(prefixIcon:Icon(Icons.search,color:green),hintText:'Search your menu'))),
   Padding(padding:const EdgeInsets.fromLTRB(15,0,15,13),child:SizedBox(width:double.infinity,child:FilledButton.icon(style:FilledButton.styleFrom(backgroundColor:green,minimumSize:const Size.fromHeight(51),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(15))),onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const FoodEditor())),icon:const Icon(Icons.add),label:const Text('Add New Item',style:TextStyle(fontWeight:FontWeight.w800))))),
   Expanded(child:items.isEmpty?Empty(icon:Icons.restaurant_menu,text:query.isEmpty?'Add your first menu item.':'No food found for "$query".'):RefreshIndicator(onRefresh:state.loadMenu,child:ListView(padding:const EdgeInsets.fromLTRB(14,0,14,20),children:items.map((x)=>FoodTile(item:x)).toList())))
  ]));
 }
}
class FoodTile extends StatelessWidget{
 const FoodTile({super.key,required this.item});final Map<String,dynamic> item;
 @override Widget build(BuildContext context){
  final state=context.read<VendorState>();final url=item['image_url']?.toString()??'';final available=item['in_stock']==true;
  return Opacity(opacity:available?1:.62,child:Container(margin:const EdgeInsets.only(bottom:12),padding:const EdgeInsets.all(10),decoration:BoxDecoration(color:available?Colors.white:const Color(0xFFF0F2F0),borderRadius:BorderRadius.circular(20),border:Border.all(color:const Color(0xFFE7EEE9))),child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
   ClipRRect(borderRadius:BorderRadius.circular(14),child:Container(width:104,height:112,color:const Color(0xFFF0F4F1),child:url.startsWith('http')?CachedNetworkImage(imageUrl:url,fit:BoxFit.cover,placeholder:(_,__)=>const Center(child:CircularProgressIndicator(strokeWidth:2,color:green)),errorWidget:(_,__,___)=>const Icon(Icons.restaurant,color:green,size:30)):const Icon(Icons.restaurant,color:green,size:30))),
   const SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text(item['name']?.toString()??'Food',maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:13,fontWeight:FontWeight.w800,color:available?const Color(0xFF17251F):const Color(0xFF87948C))),
    const SizedBox(height:3),Text(item['description']?.toString()??item['category']?.toString()??'Menu item',maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:10,color:Color(0xFF87948C))),
    const SizedBox(height:7),Text(naira.format(item['price']??0),style:TextStyle(fontSize:16,fontWeight:FontWeight.w900,color:available?green:const Color(0xFF87948C))),
    const SizedBox(height:7),Row(children:[
     Text(available?'Available':'Sold Out',style:TextStyle(fontSize:10,fontWeight:FontWeight.w700,color:available?darkGreen:const Color(0xFF87948C))),const Spacer(),
     Switch.adaptive(value:available,activeColor:green,onChanged:(v)async{try{await state.stock(item);}catch(e){if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Could not update availability: $e')));}}),
     PopupMenuButton<String>(padding:EdgeInsets.zero,onSelected:(v)async{
      if(v=='edit')Navigator.push(context,MaterialPageRoute(builder:(_)=>FoodEditor(item:item)));
      if(v=='delete'){
       final confirm=await showDialog<bool>(context:context,builder:(d)=>AlertDialog(title:const Text('Delete menu item?'),content:Text('Remove '+(item['name']??'this item').toString()+' from your menu?'),actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:const Text('Keep')),FilledButton(onPressed:()=>Navigator.pop(d,true),child:const Text('Delete'))]));
       if(confirm==true){try{await state.deleteFood(item['id'].toString());}catch(e){if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Delete failed: $e')));}}
      }
     },itemBuilder:(_)=>const[PopupMenuItem(value:'edit',child:Text('Edit item')),PopupMenuItem(value:'delete',child:Text('Delete item'))])
    ])
   ]))
  ])));
 }
}

class FoodEditor extends StatefulWidget{const FoodEditor({super.key,this.item});final Map<String,dynamic>? item;@override State<FoodEditor> createState()=>_FoodEditorState();}
class _FoodEditorState extends State<FoodEditor>{final name=TextEditingController(),desc=TextEditingController(),price=TextEditingController();String category='Main Dishes';XFile? photo;bool busy=false;List<String> get categories {final values=<String>['Main Dishes','Beans','Protein','Swallow','Soup','Soft Drink','Groceries'];final current=category.trim();if(current.isNotEmpty&&!values.contains(current))values.add(current);return values.toSet().toList();}@override void initState(){super.initState();final x=widget.item;if(x!=null){name.text=x['name']?.toString()??'';desc.text=x['description']?.toString()??'';price.text=x['price']?.toString()??'';category=x['category']?.toString()??category;}}@override Widget build(BuildContext c)=>Scaffold(appBar:AppBar(title:Text(widget.item==null?'Add food':'Edit food'),backgroundColor:bg),body:ListView(padding:const EdgeInsets.all(18),children:[OutlinedButton.icon(onPressed:()async{final p=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:82);if(p!=null)setState(()=>photo=p);},icon:const Icon(Icons.photo),label:Text(photo==null?'Choose food photo':'Photo selected')),const SizedBox(height:12),TextField(controller:name,decoration:const InputDecoration(labelText:'Food name')),const SizedBox(height:12),TextField(controller:desc,decoration:const InputDecoration(labelText:'Description'),maxLines:3),const SizedBox(height:12),TextField(controller:price,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Price (₦)')),const SizedBox(height:12),DropdownButtonFormField(value:category,decoration:const InputDecoration(labelText:'Category'),items:categories.map((x)=>DropdownMenuItem<String>(value:x,child:Text(x))).toList(),onChanged:(v)=>setState(()=>category=v??'Main Dishes')),const SizedBox(height:20),FilledButton(style:FilledButton.styleFrom(backgroundColor:green),onPressed:busy?null:()async{final p=double.tryParse(price.text);if(name.text.trim().isEmpty||p==null||p<=0){ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content:Text('Enter a food name and valid price.')));return;}setState(()=>busy=true);try{await c.read<VendorState>().saveFood(id:widget.item?['id']?.toString(),name:name.text,category:category,desc:desc.text,price:p,photo:photo);if(c.mounted)Navigator.pop(c);}catch(e){if(c.mounted)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text(e.toString())));}if(mounted)setState(()=>busy=false);},child:Text(busy?'Saving...':'Save food'))]));}

class ProfilePage extends StatefulWidget{
 const ProfilePage({super.key});
 @override State<ProfilePage> createState()=>_ProfilePageState();
}
class _ProfilePageState extends State<ProfilePage>{
 late final name=TextEditingController(text:context.read<VendorState>().store?['store_name']?.toString()??'');
 late final address=TextEditingController(text:context.read<VendorState>().store?['address']?.toString()??'');
 late final phone=TextEditingController(text:context.read<VendorState>().store?['phone']?.toString()??'');
 late final open=TextEditingController(text:context.read<VendorState>().store?['open_time']?.toString()??'08:00');
 late final close=TextEditingController(text:context.read<VendorState>().store?['close_time']?.toString()??'22:00');
 late final bank=TextEditingController(text:context.read<VendorState>().store?['bank_name']?.toString()??'');
 late final account=TextEditingController(text:context.read<VendorState>().store?['account_number']?.toString()??'');
 late final holder=TextEditingController(text:context.read<VendorState>().store?['account_name']?.toString()??'');
 bool saving=false;String storeType='restaurant';
 @override void initState(){super.initState();storeType=context.read<VendorState>().store?['store_type']?.toString()??'restaurant';}
 @override void dispose(){for(final field in [name,address,phone,open,close,bank,account,holder]){field.dispose();}super.dispose();}
 Future<void> save()async{
  final state=context.read<VendorState>();
  if(name.text.trim().isEmpty||address.text.trim().isEmpty||phone.text.trim().isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Enter your store name, address and phone number.')));return;}
  setState(()=>saving=true);
  try{
   await state.saveSettings({'store_name':name.text.trim(),'store_type':storeType,'address':address.text.trim(),'phone':phone.text.trim(),'open_time':open.text.trim(),'close_time':close.text.trim(),'bank_name':bank.text.trim(),'account_number':account.text.trim(),'account_name':holder.text.trim()});
   if(mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Store information saved.')));
  }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Could not save store information: $e')));}
  finally{if(mounted)setState(()=>saving=false);}
 }
 Future<void> withdraw(VendorState state)async{
  final store=state.store??{};
  if((store['bank_name']??'').toString().trim().isEmpty||(store['account_number']??'').toString().trim().isEmpty||(store['account_name']??'').toString().trim().isEmpty){
   ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Add and save your bank details before requesting a withdrawal.')));return;
  }
  showDialog<void>(context:context,builder:(_)=>const PayoutDialog());
 }
 @override Widget build(BuildContext context){
  final state=context.watch<VendorState>();final store=state.store!;final balance=double.tryParse(state.wallet?['available_balance']?.toString()??'0')??0;
  return Scaffold(appBar:AppBar(title:const Text('Profile',style:TextStyle(fontWeight:FontWeight.w800))),body:RefreshIndicator(onRefresh:state.load,child:ListView(padding:const EdgeInsets.fromLTRB(16,8,16,24),children:[
   Container(padding:const EdgeInsets.all(20),decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFF087B56),Color(0xFF0E9F6E),Color(0xFF22B77F)]),borderRadius:BorderRadius.circular(24),boxShadow:[BoxShadow(color:green.withOpacity(.16),blurRadius:20,offset:const Offset(0,8))]),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text('AVAILABLE WALLET BALANCE',style:TextStyle(color:Colors.white.withOpacity(.8),fontSize:10,fontWeight:FontWeight.w800,letterSpacing:1)),
    const SizedBox(height:7),Text(naira.format(balance),style:const TextStyle(color:Colors.white,fontSize:31,fontWeight:FontWeight.w900)),
    const SizedBox(height:3),Text('Total earned '+naira.format(state.wallet?['total_earned']??0),style:TextStyle(color:Colors.white.withOpacity(.8),fontSize:11)),
    const SizedBox(height:16),Row(children:[
     Expanded(child:FilledButton.icon(style:FilledButton.styleFrom(backgroundColor:Colors.white,foregroundColor:darkGreen),onPressed:()=>withdraw(state),icon:const Icon(Icons.account_balance_wallet_outlined),label:const Text('Withdraw',style:TextStyle(fontWeight:FontWeight.w800)))),
     const SizedBox(width:9),Expanded(child:OutlinedButton.icon(style:OutlinedButton.styleFrom(foregroundColor:Colors.white,side:BorderSide(color:Colors.white.withOpacity(.65))),onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const WalletPage())),icon:const Icon(Icons.history),label:const Text('Payout History')))
    ])
   ])),
   const SizedBox(height:20),
   Row(children:[const Expanded(child:Text('Store Information',style:TextStyle(fontSize:17,fontWeight:FontWeight.w800))),Container(padding:const EdgeInsets.symmetric(horizontal:9,vertical:5),decoration:BoxDecoration(color:const Color(0xFFE8F7F0),borderRadius:BorderRadius.circular(20)),child:Text(store['store_type']?.toString()??'Store',style:const TextStyle(color:darkGreen,fontSize:10,fontWeight:FontWeight.w700)))]),
   const SizedBox(height:11),
   Container(padding:const EdgeInsets.all(15),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(21),border:Border.all(color:const Color(0xFFE7EEE9))),child:Column(children:[
    profileField(name,'Store name',Icons.storefront),const SizedBox(height:10),Row(children:[if((store['store_logo_url']??'').toString().startsWith('http'))ClipRRect(borderRadius:BorderRadius.circular(12),child:CachedNetworkImage(imageUrl:store['store_logo_url'].toString(),width:54,height:54,fit:BoxFit.cover)),if((store['store_logo_url']??'').toString().startsWith('http'))const SizedBox(width:10),Expanded(child:OutlinedButton.icon(onPressed:()async{final picked=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:85);if(picked==null)return;try{final bytes=await picked.readAsBytes();final path='${state.vendorId}/store-logo-${DateTime.now().millisecondsSinceEpoch}.jpg';await db.storage.from('vendor-menu-images').uploadBinary(path,bytes,fileOptions:const FileOptions(contentType:'image/jpeg',upsert:true));final url=db.storage.from('vendor-menu-images').getPublicUrl(path);await state.saveSettings({'store_logo_url':url});if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Restaurant logo updated.')));}catch(e){if(context.mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Logo upload failed: $e')));}},icon:const Icon(Icons.image_outlined),label:const Text('Change restaurant logo')))],),const SizedBox(height:10),
    DropdownButtonFormField<String>(value:storeType,decoration:const InputDecoration(prefixIcon:Icon(Icons.category_outlined,color:green,size:18),labelText:'Store category',isDense:true),items:const [DropdownMenuItem(value:'restaurant',child:Text('Restaurant')),DropdownMenuItem(value:'supermarket',child:Text('Supermarket')),DropdownMenuItem(value:'grocery',child:Text('Grocery')),DropdownMenuItem(value:'convenience',child:Text('Convenience store')),DropdownMenuItem(value:'drinks',child:Text('Drinks')),DropdownMenuItem(value:'household',child:Text('Household'))],onChanged:(v)=>setState(()=>storeType=v??'restaurant')),const SizedBox(height:10),
    profileField(address,'Store address',Icons.location_on_outlined,maxLines:2),const SizedBox(height:10),
    profileField(phone,'Store phone',Icons.phone,keyboard:TextInputType.phone),const SizedBox(height:10),
    Row(children:[Expanded(child:profileField(open,'Opening time',Icons.schedule)),const SizedBox(width:9),Expanded(child:profileField(close,'Closing time',Icons.schedule))]),
    const Divider(height:25,color:Color(0xFFE7EEE9)),
    const Align(alignment:Alignment.centerLeft,child:Text('Payout bank details',style:TextStyle(fontSize:12,fontWeight:FontWeight.w800,color:Color(0xFF526158)))),
    const SizedBox(height:10),profileField(bank,'Bank name',Icons.account_balance),const SizedBox(height:10),
    profileField(account,'Account number',Icons.numbers,keyboard:TextInputType.number),const SizedBox(height:10),
    profileField(holder,'Account name',Icons.person_outline),const SizedBox(height:14),
    SizedBox(width:double.infinity,child:FilledButton(style:FilledButton.styleFrom(backgroundColor:green,minimumSize:const Size.fromHeight(48),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(14))),onPressed:saving?null:save,child:saving?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2,color:Colors.white)):const Text('Save Store Information',style:TextStyle(fontWeight:FontWeight.w800))))
   ])),
   const SizedBox(height:18),const Text('Business',style:TextStyle(fontSize:15,fontWeight:FontWeight.w800)),const SizedBox(height:6),
   profileAction(context,Icons.insights_outlined,'Performance','Sales and order performance',()=>showModalBottomSheet<void>(context:context,shape:const RoundedRectangleBorder(borderRadius:BorderRadius.vertical(top:Radius.circular(24))),builder:(_)=>Padding(padding:const EdgeInsets.all(22),child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('Store performance',style:TextStyle(fontSize:18,fontWeight:FontWeight.w800)),const SizedBox(height:14),Text('Total orders: '+state.orders.length.toString()),Text('Lifetime earnings: '+naira.format(state.wallet?['total_earned']??0)),Text('Store rating: '+(store['rating']??'Not rated yet').toString()),const SizedBox(height:18)])))),
   profileAction(context,Icons.receipt_long_outlined,'Payout History','Wallet transactions and withdrawals',()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const WalletPage()))),
   profileAction(context,Icons.settings_outlined,'Settings',state.soundEnabled?'Sound and vibration are on':'Sound and vibration are off',()=>showDialog<void>(context:context,builder:(d)=>AlertDialog(title:const Text('New order alerts'),content:SwitchListTile(contentPadding:EdgeInsets.zero,title:const Text('Sound and vibration'),value:state.soundEnabled,onChanged:(v){state.setSoundEnabled(v);Navigator.pop(d);}),actions:[TextButton(onPressed:()=>Navigator.pop(d),child:const Text('Close'))]))),
   profileAction(context,Icons.support_agent,'Zenzora Support','Chat with our team about orders or customer issues',()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const VendorSupportPage()))),
   profileAction(context,Icons.logout,'Sign out','Sign out of this vendor account',()=>db.auth.signOut(),danger:true)
  ])));
 }
 Widget profileField(TextEditingController controller,String label,IconData icon,{TextInputType keyboard=TextInputType.text,int maxLines=1})=>TextField(controller:controller,keyboardType:keyboard,maxLines:maxLines,style:const TextStyle(fontSize:12,color:Color(0xFF17251F)),decoration:InputDecoration(prefixIcon:Icon(icon,color:green,size:18),labelText:label,isDense:true,contentPadding:const EdgeInsets.symmetric(horizontal:12,vertical:13)));
 Widget profileAction(BuildContext context,IconData icon,String title,String subtitle,VoidCallback onTap,{bool danger=false})=>ListTile(contentPadding:const EdgeInsets.symmetric(horizontal:4),leading:Container(width:38,height:38,decoration:BoxDecoration(color:danger?const Color(0xFFFFF0EF):const Color(0xFFE8F7F0),borderRadius:BorderRadius.circular(12)),child:Icon(icon,color:danger?const Color(0xFFB42318):green,size:19)),title:Text(title,style:TextStyle(fontSize:12,fontWeight:FontWeight.w700,color:danger?const Color(0xFFB42318):const Color(0xFF17251F))),subtitle:Text(subtitle,style:const TextStyle(fontSize:10,color:Color(0xFF87948C))),trailing:const Icon(Icons.chevron_right,color:Color(0xFF87948C)),onTap:onTap);
}

class VendorSupportPage extends StatefulWidget {
 const VendorSupportPage({super.key});
 @override State<VendorSupportPage> createState()=>_VendorSupportPageState();
}
class _VendorSupportPageState extends State<VendorSupportPage> {
 final controller=TextEditingController();bool sending=false;
 @override void dispose(){controller.dispose();super.dispose();}
 Future<void> send() async {
  final text=controller.text.trim();if(text.isEmpty||sending)return;
  final vendorId=context.read<VendorState>().vendorId;
  setState(()=>sending=true);
  try {await db.from('vendor_support_messages').insert({'vendor_id':vendorId,'sender_type':'vendor','message':text,'status':'open'});if(mounted)controller.clear();}
  catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Message not sent: $e')));}
  finally{if(mounted)setState(()=>sending=false);}
 }
 @override Widget build(BuildContext context) {
  final vendorId=context.watch<VendorState>().vendorId;
  return Scaffold(appBar:AppBar(title:const Text('Zenzora Support')),body:Column(children:[
   const Padding(padding:EdgeInsets.all(14),child:Text('Tell our support team about an order problem, customer complaint, payment issue or anything affecting your store.',style:TextStyle(color:Colors.black54))),
   Expanded(child:StreamBuilder<List<Map<String,dynamic>>>(stream:db.from('vendor_support_messages').stream(primaryKey:['id']).eq('vendor_id',vendorId).order('created_at'),builder:(context,snapshot){
    if(snapshot.hasError)return Center(child:Text('Could not load support chat: ${snapshot.error}'));
    if(!snapshot.hasData)return const Center(child:CircularProgressIndicator(color:green));
    final messages=snapshot.data!;
    if(messages.isEmpty)return const Center(child:Text('No support messages yet. Send us a message and our team will follow up.'));
    return ListView.builder(padding:const EdgeInsets.all(14),itemCount:messages.length,itemBuilder:(context,i){
     final m=messages[i];final mine=m['sender_type']=='vendor';
     return Align(alignment:mine?Alignment.centerRight:Alignment.centerLeft,child:Container(margin:const EdgeInsets.only(bottom:9),padding:const EdgeInsets.all(12),constraints:const BoxConstraints(maxWidth:300),decoration:BoxDecoration(color:mine?const Color(0xFFE8F7F0):const Color(0xFFF1F3F2),borderRadius:BorderRadius.circular(14)),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(m['message']?.toString()??''),const SizedBox(height:4),Text(mine?'You':'Zenzora Support',style:const TextStyle(fontSize:10,color:Colors.black45))])));
    });
   })),
   SafeArea(top:false,child:Padding(padding:const EdgeInsets.all(12),child:Row(children:[Expanded(child:TextField(controller:controller,minLines:1,maxLines:4,decoration:const InputDecoration(hintText:'Message Zenzora Support...',border:OutlineInputBorder()))),const SizedBox(width:8),IconButton.filled(onPressed:sending?null:send,icon:sending?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.send),style:IconButton.styleFrom(backgroundColor:green,foregroundColor:Colors.white))])))
  ]));
 }
}

class SettingsPage extends StatefulWidget{const SettingsPage({super.key});@override State<SettingsPage> createState()=>_SettingsPageState();}
class _SettingsPageState extends State<SettingsPage>{late final s=context.read<VendorState>();late final address=TextEditingController(text:s.store?['address']?.toString()??'');late final phone=TextEditingController(text:s.store?['phone']?.toString()??'');late final open=TextEditingController(text:s.store?['open_time']?.toString()??'09:00');late final close=TextEditingController(text:s.store?['close_time']?.toString()??'22:00');late final bank=TextEditingController(text:s.store?['bank_name']?.toString()??'');late final acct=TextEditingController(text:s.store?['account_number']?.toString()??'');late final holder=TextEditingController(text:s.store?['account_name']?.toString()??'');@override Widget build(BuildContext c)=>Scaffold(appBar:AppBar(title:const Text('Store settings'),backgroundColor:bg),body:ListView(padding:const EdgeInsets.all(18),children:[for(final pair in [[address,'Address'],[phone,'Phone'],[open,'Opening time'],[close,'Closing time'],[bank,'Bank name'],[acct,'Account number'],[holder,'Account name']])... [TextField(controller:pair[0] as TextEditingController,decoration:InputDecoration(labelText:pair[1] as String)),const SizedBox(height:12)],FilledButton(style:FilledButton.styleFrom(backgroundColor:green),onPressed:()async{await s.saveSettings({'address':address.text,'phone':phone.text,'open_time':open.text,'close_time':close.text,'bank_name':bank.text,'account_number':acct.text,'account_name':holder.text});if(c.mounted)Navigator.pop(c);},child:const Text('Save changes'))]));}

class WalletPage extends StatefulWidget{const WalletPage({super.key});@override State<WalletPage> createState()=>_WalletPageState();}
class _WalletPageState extends State<WalletPage>{
 bool show=true;
 @override Widget build(BuildContext context){
  final state=context.watch<VendorState>();
  return Scaffold(appBar:AppBar(title:const Text('Wallet & Payouts',style:TextStyle(fontWeight:FontWeight.w800))),body:RefreshIndicator(onRefresh:state.loadWallet,child:ListView(padding:const EdgeInsets.all(18),children:[
   Container(padding:const EdgeInsets.all(20),decoration:BoxDecoration(gradient:const LinearGradient(colors:[darkGreen,green]),borderRadius:BorderRadius.circular(22)),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Row(children:[const Expanded(child:Text('Available balance',style:TextStyle(color:Colors.white))),IconButton(onPressed:()=>setState(()=>show=!show),color:Colors.white,icon:Icon(show?Icons.visibility:Icons.visibility_off))]),
    Text(show?naira.format(state.wallet?['available_balance']??0):'₦ ••••••',style:const TextStyle(fontSize:29,fontWeight:FontWeight.w900,color:Colors.white)),
    Text('Total earned: '+naira.format(state.wallet?['total_earned']??0),style:const TextStyle(color:Colors.white70,fontSize:11))
   ])),
   const SizedBox(height:12),SizedBox(width:double.infinity,child:FilledButton(style:FilledButton.styleFrom(backgroundColor:green),onPressed:()=>showDialog(context:context,builder:(_)=>const PayoutDialog()),child:const Text('Request Withdrawal'))),
   const SizedBox(height:20),const Text('Withdrawal Requests',style:TextStyle(fontSize:16,fontWeight:FontWeight.w800)),
   if(state.withdrawals.isEmpty)const Empty(icon:Icons.account_balance_outlined,text:'Your withdrawal requests will appear here.'),
   ...state.withdrawals.map((x){final status=(x['status']??'pending').toString();final statusColor=status=='paid'?green:status=='rejected'?const Color(0xFFB42318):const Color(0xFFB7791F);return ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.account_balance_wallet_outlined,color:green),title:Text(naira.format(x['amount']??0),style:const TextStyle(fontWeight:FontWeight.w700)),subtitle:Text(DateFormat('d MMM yyyy · h:mm a').format(DateTime.tryParse(x['created_at']?.toString()??'')??DateTime.now())),trailing:Text(status.toUpperCase(),style:TextStyle(color:statusColor,fontSize:10,fontWeight:FontWeight.w800)));}),
   const Divider(height:26,color:Color(0xFFE7EEE9)),const Text('Wallet Transactions',style:TextStyle(fontSize:16,fontWeight:FontWeight.w800)),
   if(state.transactions.isEmpty)const Empty(icon:Icons.receipt_long,text:'Transactions will appear here.'),
   ...state.transactions.map((x)=>ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.swap_horiz,color:green),title:Text(x['type']?.toString()??'Transaction'),subtitle:Text(x['created_at']?.toString()??''),trailing:Text(naira.format(x['amount']??0),style:const TextStyle(fontWeight:FontWeight.w700))))
  ])));
 }
}

class PayoutDialog extends StatefulWidget{const PayoutDialog({super.key});@override State<PayoutDialog> createState()=>_PayoutDialogState();}
class _PayoutDialogState extends State<PayoutDialog>{final amount=TextEditingController();@override Widget build(BuildContext c)=>AlertDialog(backgroundColor:panel,title:const Text('Request payout'),content:TextField(controller:amount,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Amount (₦)')),actions:[TextButton(onPressed:()=>Navigator.pop(c),child:const Text('Cancel')),FilledButton(onPressed:()async{final v=double.tryParse(amount.text);final s=c.read<VendorState>();final balance=double.tryParse(s.wallet?['available_balance']?.toString()??'0')??0;if(v==null||v<=0||v>balance){ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content:Text('Enter an amount within your balance.')));return;}try{await s.payout(v);if(c.mounted){Navigator.pop(c);ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content:Text('Withdrawal request submitted for admin review.')));}try{await s.loadWallet();}catch(refreshError){debugPrint('Wallet refresh after payout request failed: $refreshError');}}catch(e){if(c.mounted)ScaffoldMessenger.of(c).showSnackBar(SnackBar(content:Text('Payout request blocked by database permissions: '+e.toString())));}},style:FilledButton.styleFrom(backgroundColor:green),child:const Text('Submit request'))]);}

class Empty extends StatelessWidget{const Empty({super.key,required this.icon,required this.text});final IconData icon;final String text;@override Widget build(BuildContext c)=>Center(child:Padding(padding:const EdgeInsets.all(30),child:Column(mainAxisSize:MainAxisSize.min,children:[Icon(icon,color:green,size:42),const SizedBox(height:10),Text(text,textAlign:TextAlign.center,style:const TextStyle(color:Colors.black54))])));}
