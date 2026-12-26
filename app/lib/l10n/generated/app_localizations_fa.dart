// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Persian (`fa`).
class AppLocalizationsFa extends AppLocalizations {
  AppLocalizationsFa([String locale = 'fa']) : super(locale);

  @override
  String get appTitle => 'NexVPN';

  @override
  String get protocolName => 'پروکسی HTTPS';

  @override
  String get providerLabel => 'ارائه‌دهندهٔ VPN';

  @override
  String get providerWindscribe => 'Windscribe';

  @override
  String get providerFirefox => 'Firefox IP Protection';

  @override
  String get signInSubtitleFirefox => 'با حساب Mozilla خود وارد شوید.';

  @override
  String get emailLabel => 'ایمیل';

  @override
  String get emailHint => 'you@example.com';

  @override
  String get twoFactorHelpFirefox =>
      'کد را از ایمیل یا برنامهٔ احراز هویت وارد کنید.';

  @override
  String get firefoxUnofficialNote =>
      'کلاینت غیررسمی. وابسته به Mozilla یا Firefox نیست.';

  @override
  String get firefoxPortHint =>
      'Firefox IP Protection پورت پروکسی HTTPS را از فهرست سرورها انتخاب می‌کند.';

  @override
  String get errorQuotaExceeded => 'سهمیهٔ دادهٔ این حساب تمام شده است.';

  @override
  String get signInTitle => 'خوش آمدید';

  @override
  String get signInSubtitle => 'با حساب Windscribe خود وارد شوید.';

  @override
  String get usernameLabel => 'نام کاربری';

  @override
  String get usernameHint => 'نام کاربری Windscribe';

  @override
  String get passwordLabel => 'گذرواژه';

  @override
  String get passwordHint => 'گذرواژه';

  @override
  String get twoFactorLabel => 'کد تأیید دو مرحله‌ای';

  @override
  String get twoFactorHint => 'کد ۶ رقمی';

  @override
  String get twoFactorHelp => 'کد برنامه احراز هویت را وارد کنید.';

  @override
  String get signInButton => 'ورود';

  @override
  String get signingIn => 'در حال ورود...';

  @override
  String get captchaTitle => 'تأیید هویت انسانی';

  @override
  String get captchaHint => 'قطعه معما را به جای درست بکشید.';

  @override
  String get captchaVerify => 'تأیید و ورود';

  @override
  String get captchaRequired => 'Windscribe یک بررسی انسانی خواسته است.';

  @override
  String get cancel => 'لغو';

  @override
  String get errorNetwork =>
      'ارتباط با Windscribe برقرار نشد. اتصال را بررسی کنید.';

  @override
  String get errorTimeout => 'درخواست منقضی شد. دوباره تلاش کنید.';

  @override
  String get errorInvalidCredentials => 'نام کاربری یا گذرواژه نادرست است.';

  @override
  String get errorRateLimited =>
      'تعداد تلاش‌های ناموفق زیاد است. کمی صبر کنید.';

  @override
  String get errorSessionInvalid => 'نشست دیگر معتبر نیست. دوباره وارد شوید.';

  @override
  String get errorSessionExpired => 'نشست منقضی شد. دوباره وارد شوید.';

  @override
  String get errorNotAvailable => 'برای این نوع اتصال در دسترس نیست.';

  @override
  String get errorAccountSuspended => 'این حساب تعلیق شده است.';

  @override
  String get errorIpBlocked => 'فعالیت شبکه علامت‌گذاری شد. بعداً تلاش کنید.';

  @override
  String get errorAuthHashMissing => 'امضای درخواست رد شد.';

  @override
  String get errorAuthTokenInvalid =>
      'توکن تأیید ورود منقضی شد. دوباره تلاش کنید.';

  @override
  String get errorSessionCreate => 'ساخت نشست کاربر ممکن نشد.';

  @override
  String get errorTwoFactorRequired => 'کد تأیید دو مرحله‌ای را وارد کنید.';

  @override
  String get errorTwoFactorInvalid => 'کد تأیید دو مرحله‌ای نادرست است.';

  @override
  String get errorCaptchaFailed =>
      'بررسی انسانی پذیرفته نشد. دوباره تلاش کنید.';

  @override
  String get errorServerUnavailable =>
      'هیچ سروری در دسترس نیست. فهرست را تازه کنید.';

  @override
  String get errorProxyAuthRequired => 'پروکسی اعتبارنامه‌ها را رد کرد.';

  @override
  String get errorDns => 'تفکیک DNS برای سرور پروکسی ناموفق بود.';

  @override
  String get errorTcp => 'برقراری اتصال TCP به پورت پروکسی ممکن نشد.';

  @override
  String get errorTlsError => 'اتصال امن برقرار نشد. گواهی سرور معتبر نیست.';

  @override
  String get errorTraffic =>
      'پروکسی متصل شد، اما عبور ترافیک از تونل ناموفق بود.';

  @override
  String get errorProbeTimeout => 'بررسی پروکسی منقضی شد.';

  @override
  String get errorProbeFailed => 'بررسی پروکسی ناموفق بود.';

  @override
  String get errorAutoSwitchExhausted =>
      'تعویض خودکار متوقف شد — فعلاً سرور سالمی در دسترس نیست.';

  @override
  String get errorAdminRequired => 'برای تونل دسترسی مدیر لازم است.';

  @override
  String get errorElevationCancelled =>
      'مجوز مدیر سیستم رد شد. برای اتصال، درخواست را تأیید کنید.';

  @override
  String get errorWintunMissing => 'فایل WinTUN کنار هسته وجود ندارد.';

  @override
  String get errorTunCollision =>
      'همه زیرشبکه‌های پیشنهادی تونل با آداپتورها یا مسیرهای فعلی تداخل داشتند.';

  @override
  String get errorCoreUnavailable => 'هسته VPN در این دستگاه در دسترس نیست.';

  @override
  String get errorCoreStartFailed => 'هسته VPN اجرا نشد.';

  @override
  String get errorCoreExited => 'هسته VPN به‌طور غیرمنتظره متوقف شد.';

  @override
  String get errorStorage => 'دسترسی به حافظه امن ممکن نیست.';

  @override
  String get errorUnknown => 'خطایی رخ داد.';

  @override
  String get stateNotConnected => 'قطع';

  @override
  String get stateConnecting => 'در حال اتصال...';

  @override
  String get stateConnected => 'متصل';

  @override
  String get stateSwitching => 'در حال تغییر...';

  @override
  String get stateReconnecting => 'در حال اتصال مجدد...';

  @override
  String get stateDisconnecting => 'در حال قطع...';

  @override
  String get stateCancelling => 'در حال لغو...';

  @override
  String get stateError => 'اتصال ناموفق';

  @override
  String get orbConnect => 'اتصال';

  @override
  String get orbDisconnect => 'قطع';

  @override
  String get orbCancel => 'لغو';

  @override
  String get orbRetry => 'تلاش دوباره';

  @override
  String get orbBusy => 'صبر کنید';

  @override
  String get tapToConnect => 'برای شروع تونل رمزنگاری‌شده لمس کنید';

  @override
  String get tapToDisconnect => 'برای قطع امن لمس کنید';

  @override
  String get tapToCancel => 'برای لغو تلاش لمس کنید';

  @override
  String get phaseResolving => 'در حال بررسی سرور و پورت...';

  @override
  String get phaseStartingCore => 'در حال راه‌اندازی موتور تونل...';

  @override
  String get phaseVerifyingPath => 'در حال بررسی مسیر ترافیک HTTPS...';

  @override
  String get phaseFindingHealthy => 'در حال یافتن سرور سالم...';

  @override
  String get phaseSwitchingServer => 'در حال تغییر امن سرور...';

  @override
  String get phaseAutoSwitching => 'تعویض خودکار به سرور سالم...';

  @override
  String get phaseCancellingText => 'در حال توقف امن موتور...';

  @override
  String get autoSwitchedNote => 'پس از قطع ترافیک به‌صورت خودکار تعویض شد';

  @override
  String get connectionSection => 'اتصال';

  @override
  String get proxyPortLabel => 'پورت پروکسی';

  @override
  String get proxyPortAuto => 'خودکار';

  @override
  String get proxyPortHint =>
      'پورت‌های تأییدشدهٔ پروکسی HTTPS وینداسکرایب (443 / 9443).';

  @override
  String get autoSwitchLabel => 'تعویض خودکار';

  @override
  String get autoSwitchHint =>
      'پس از قطع واقعی ترافیک، به بهترین سرور سالم و مجاز تعویض شود.';

  @override
  String get autoSwitchIntervalLabel => 'بازهٔ بررسی';

  @override
  String get autoSwitchOff => 'خاموش';

  @override
  String secondsShort(int sec) {
    return '$sec ثانیه';
  }

  @override
  String get activePortLabel => 'پورت فعال';

  @override
  String autoSwitchActiveBadge(int sec) {
    return 'خودکار · $secث';
  }

  @override
  String get statusProbing => 'بررسی مسیر پروکسی...';

  @override
  String get connectionDetails => 'جزئیات اتصال';

  @override
  String get proxyProbe => 'بررسی مسیر پروکسی';

  @override
  String get probeNotRun => 'هنوز بررسی نشده';

  @override
  String get probeOk => 'موفق';

  @override
  String get probeFailedLabel => 'ناموفق';

  @override
  String probeRttMs(int ms) {
    return '$ms میلی‌ثانیه';
  }

  @override
  String get runProbe => 'بررسی کنید';

  @override
  String get activeServer => 'سرور فعال';

  @override
  String get chooseServer => 'انتخاب سرور';

  @override
  String get bestLocation => 'بهترین موقعیت';

  @override
  String get bestLocationSubtitle =>
      'بگذارید Windscribe نزدیک‌ترین سرور را انتخاب کند.';

  @override
  String get bestLocationSubtitleFirefox =>
      'بگذارید Firefox IP Protection نزدیک‌ترین سرور را انتخاب کند.';

  @override
  String get serverFreeTag => 'رایگان';

  @override
  String get serverProTag => 'حرفه‌ای';

  @override
  String get serverLockedHint => 'برای حساب رایگان قفل است';

  @override
  String get navConnect => 'اتصال';

  @override
  String get navServers => 'سرورها';

  @override
  String get navSettings => 'تنظیمات';

  @override
  String get serversTitle => 'سرورها';

  @override
  String get serversSearchHint => 'جستجوی کشور یا شهر';

  @override
  String get filterAll => 'همه';

  @override
  String get filterFree => 'رایگان';

  @override
  String get filterPro => 'حرفه‌ای';

  @override
  String get serversEmpty => 'سروری با جستجوی شما مطابقت ندارد.';

  @override
  String get serversLoading => 'در حال بارگذاری سرورها...';

  @override
  String get serversError => 'بارگذاری فهرست سرورها ممکن نشد.';

  @override
  String get retry => 'تلاش دوباره';

  @override
  String get selectedServer => 'سرور انتخاب‌شده';

  @override
  String get switchServer => 'تغییر سرور';

  @override
  String get connectToServer => 'اتصال';

  @override
  String get settingsTitle => 'تنظیمات';

  @override
  String get accountSection => 'حساب';

  @override
  String get planFree => 'رایگان';

  @override
  String get planPro => 'حرفه‌ای';

  @override
  String get accountStatusActive => 'فعال';

  @override
  String get accountStatusExpired => 'پایان داده یا منقضی';

  @override
  String get accountStatusSuspended => 'تعلیق‌شده';

  @override
  String get sessionSecured => 'نشست در حافظه امن سیستم نگهداری می‌شود';

  @override
  String get dataUsed => 'داده مصرف‌شده';

  @override
  String get unlimited => 'نامحدود';

  @override
  String quotaOf(String used, String max) {
    return '$used از $max';
  }

  @override
  String get signOut => 'خروج';

  @override
  String get appearance => 'ظاهر';

  @override
  String get theme => 'پوسته';

  @override
  String get themeSystem => 'سیستم';

  @override
  String get themeLight => 'روشن';

  @override
  String get themeDark => 'تیره';

  @override
  String get language => 'زبان';

  @override
  String get languageEnglish => 'English';

  @override
  String get languagePersian => 'فارسی';

  @override
  String get diagnostics => 'عیب‌یابی';

  @override
  String get logsTitle => 'گزارش‌های پاک‌شده';

  @override
  String get logsEmpty => 'هنوز گزارشی نیست.';

  @override
  String get copyLogs => 'کپی گزارش‌ها';

  @override
  String get logsCopied => 'گزارش‌ها کپی شد.';

  @override
  String get redactedNote =>
      'توکن‌ها، گذرواژه‌ها و هدرهای احراز هویت حذف می‌شوند.';

  @override
  String get about => 'درباره';

  @override
  String versionLabel(String version) {
    return 'نسخه $version';
  }

  @override
  String get licenseLabel => 'مجوز: GPL-3.0-or-later';

  @override
  String get unofficialNote => 'کلاینت غیررسمی. وابسته به Windscribe نیست.';

  @override
  String get adminHint =>
      'NexVPN هنگام اتصال به‌طور خودکار دسترسی مدیر را درخواست می‌کند تا هسته بتواند رابط WinTUN بسازد.';

  @override
  String get signInToConnect => 'برای اتصال وارد شوید';

  @override
  String get signInToConnectHint =>
      'برای ورود با حساب Windscribe خود، تنظیمات را باز کنید.';

  @override
  String get signInToLoadServers =>
      'برای بارگذاری سرورها در تنظیمات وارد شوید.';

  @override
  String get openSettingsAccount => 'باز کردن حساب';

  @override
  String get signedOutLabel => 'خارج‌شده';

  @override
  String get restoringSession => 'در حال بازیابی نشست...';

  @override
  String get probeTargetLabel => 'هدف بررسی';

  @override
  String get latencyBreakdown => 'تفکیک تأخیر';

  @override
  String get phaseDns => 'DNS';

  @override
  String get phaseTcp => 'TCP';

  @override
  String get phaseProxyTls => 'TLS پروکسی';

  @override
  String get phaseProxyAuth => 'احراز هویت';

  @override
  String get phaseTargetTls => 'TLS مقصد';

  @override
  String get phaseHttp => 'اولین HTTP';

  @override
  String get phaseSetup => 'راه‌اندازی';

  @override
  String get phaseWarmRtt => 'RTT گرم';

  @override
  String get phaseTotal => 'کل سرد';

  @override
  String get tunnelAddress => 'زیرشبکه تونل';

  @override
  String get reconnect => 'اتصال مجدد';

  @override
  String get retrySession => 'تلاش دوباره نشست';

  @override
  String get winMinimize => 'کوچک‌سازی';

  @override
  String get winMaximize => 'بزرگ‌سازی';

  @override
  String get winRestore => 'بازگردانی';

  @override
  String get winClose => 'بستن';

  @override
  String get toggleTheme => 'تغییر پوسته';

  @override
  String get warmRttHint => 'زمان رفت‌وبرگشت HTTP گرم روی اتصال فعال تونل';

  @override
  String get coldHttpHint =>
      'زمان پاسخ اولین درخواست HTTP HEAD (بدون زمان راه‌اندازی)';

  @override
  String get clearSearch => 'پاک کردن جستجو';

  @override
  String get checking => 'در حال بررسی...';

  @override
  String hostsCount(int count) {
    return '$count میزبان';
  }

  @override
  String get sortDefault => 'پیش‌فرض';

  @override
  String get sortLatency => 'تأخیر';

  @override
  String get measureLatency => 'پینگ';

  @override
  String get refreshServers => 'تازه‌سازی';

  @override
  String get updatingServers => 'در حال بروزرسانی...';

  @override
  String get stopMeasuring => 'توقف';

  @override
  String get latencyUnreachable => 'غیرقابل‌دسترس';

  @override
  String get bestLocationMeasuring => 'در حال یافتن سریع‌ترین موقعیت...';

  @override
  String get bestLocationUnreachable =>
      'سرور در دسترس پیدا نشد — برای تلاش دوباره لمس کنید.';

  @override
  String get bestLocationAutoTag => 'خودکار';

  @override
  String get activeTag => 'فعال';

  @override
  String locationsCount(int count) {
    return '$count موقعیت';
  }

  @override
  String citiesCount(int count) {
    return '$count شهر';
  }

  @override
  String get probeKeptActive => 'بررسی منقضی شد — تونل فعال ماند.';

  @override
  String get sessionOfflineNote =>
      'استفاده از نشست ذخیره‌شده — API فعلاً در دسترس نیست.';

  @override
  String get serversStaleNote =>
      'نمایش فهرست ذخیره‌شده سرورها — تازه‌سازی ناموفق بود.';

  @override
  String get updateTitle => 'به‌روزرسانی نرم‌افزار';

  @override
  String get updateCheck => 'بررسی به‌روزرسانی';

  @override
  String get updateUnavailable =>
      'به‌روزرسانی تأییدشده برای این نسخه تنظیم نشده است.';

  @override
  String get updateCurrent => 'به‌روز';

  @override
  String updateAvailable(String version) {
    return 'نسخهٔ $version موجود است';
  }

  @override
  String updateSize(String size) {
    return 'حجم دانلود: $size مگابایت';
  }

  @override
  String get updateChanges => 'تغییرات نسخه';

  @override
  String get updateDownload => 'دانلود به‌روزرسانی';

  @override
  String get updateInstall => 'نصب به‌روزرسانی';

  @override
  String get updateCancel => 'لغو';

  @override
  String get updateChecking => 'در حال بررسی اطلاعات امضاشدهٔ انتشار…';

  @override
  String get updatePreparing => 'در حال آماده‌سازی نصب‌کنندهٔ تأییدشده…';

  @override
  String updateProgress(int percent) {
    return 'در حال دانلود… $percent٪';
  }

  @override
  String updateInstallTitle(String version) {
    return 'نسخهٔ $version نصب شود؟';
  }

  @override
  String get updateInstallConfirm =>
      'ممکن است برنامه هنگام نصب بسته شود. نصب‌کنندهٔ سیستم برای ادامه تأیید شما را می‌خواهد. وی‌پی‌ان باید قطع بماند.';

  @override
  String get updateNetworkFailed =>
      'ارتباط با انتشارهای گیت‌هاب برقرار نشد. بعداً تلاش کنید.';

  @override
  String get updateVerificationFailed =>
      'اعتبارسنجی انتشار ناموفق بود. هیچ به‌روزرسانی نصب نمی‌شود.';

  @override
  String get updateDownloadFailed =>
      'دانلود ناقص بود یا هش فایل مطابقت نداشت. دوباره دانلود کنید.';

  @override
  String get updateCancelled => 'به‌روزرسانی لغو شد.';

  @override
  String get updateInstallFailed =>
      'نصب‌کنندهٔ سیستم باز نشد یا فایل را رد کرد.';

  @override
  String get updateDisconnectFirst =>
      'قبل از نصب به‌روزرسانی وی‌پی‌ان را قطع کنید.';

  @override
  String get updateInstallPermission =>
      'اجازهٔ نصب از نکس وی‌پی‌ان را در تنظیمات اندروید فعال کنید، سپس بازگردید و دوباره نصب را بزنید.';

  @override
  String get updateInstallerOpened =>
      'نصب‌کنندهٔ سیستم باز شد. نصب را در همان‌جا کامل کنید.';
}
