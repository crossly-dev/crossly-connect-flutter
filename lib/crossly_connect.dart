/// crossly_connect: connect a seller's marketplace account to Crossly from a partner's Flutter app, through the
/// seller's own IP-pinned proxy. README.md has the flow.
library crossly_connect;

export 'src/api.dart' show CrosslyConnectApi, UploadBody, UploadResponse, defaultApiBaseUrl;
export 'src/connect_view.dart'
    show
        CrosslyConnectBlockedBuilder,
        CrosslyConnectCompleteBuilder,
        CrosslyConnectControlsBuilder,
        CrosslyConnectControlsState,
        CrosslyConnectErrorCallback,
        CrosslyConnectPhase,
        CrosslyConnectView;
export 'src/crossly_connect.dart' show CrosslyConnect, OpenAuthSession;
export 'src/exception.dart';
export 'src/login_matchers.dart' show CompiledMatchers, isLoggedInUrl;
export 'src/models.dart';
export 'src/platform.dart' show AuthSessionResult;
