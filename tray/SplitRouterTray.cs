using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace SplitRouterTray
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            bool createdNew;
            using (var mutex = new Mutex(true, "SplitRouterTraySingleInstance", out createdNew))
            {
                if (!createdNew) return;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new TrayAppContext());
            }
        }
    }

    internal sealed class TrayAppContext : ApplicationContext
    {
        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        private static extern bool DestroyIcon(IntPtr handle);

        private readonly string _baseDir;
        private readonly NotifyIcon _tray;
        private readonly System.Windows.Forms.Timer _timer;
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer();

        private readonly ToolStripMenuItem _statusItem;
        private readonly ToolStripMenuItem _usageItem;
        private readonly ToolStripMenuItem _autoPlugItem;
        private readonly ToolStripMenuItem _modeAuto;
        private readonly ToolStripMenuItem _modePhone;
        private readonly ToolStripMenuItem _modeWifi;

        private Icon _greenIcon;
        private Icon _blueIcon;
        private Icon _amberIcon;

        public TrayAppContext()
        {
            _baseDir = AppDomain.CurrentDomain.BaseDirectory;
            _greenIcon = CreateDotIcon(Color.FromArgb(34, 197, 94));
            _blueIcon  = CreateDotIcon(Color.FromArgb(59, 130, 246));
            _amberIcon = CreateDotIcon(Color.FromArgb(245, 158, 11));

            _statusItem   = new ToolStripMenuItem("Route: checking...") { Enabled = false };
            _usageItem    = new ToolStripMenuItem("Usage: 0.0 MB today | 0.0 MB month") { Enabled = false };
            _autoPlugItem = new ToolStripMenuItem("Auto-Detect on Plug", null, (s, e) => ToggleAutoPlug());

            _modeAuto  = new ToolStripMenuItem("Auto (Plug & Probe)", null, (s, e) => SetMode("auto"));
            _modePhone = new ToolStripMenuItem("Force PhoneUSB", null, (s, e) => SetMode("phone-out"));
            _modeWifi  = new ToolStripMenuItem("Force Wi-Fi", null, (s, e) => SetMode("wifi-out"));

            var menu = new ContextMenuStrip();
            menu.Items.Add(_statusItem);
            menu.Items.Add(_usageItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(_autoPlugItem);
            menu.Items.Add(_modeAuto);
            menu.Items.Add(_modePhone);
            menu.Items.Add(_modeWifi);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Open Web Dashboard", null, (s, e) => OpenDashboard());
            menu.Items.Add("Open Logs / Config Folder", null, (s, e) => Process.Start("explorer.exe", _baseDir));
            menu.Items.Add("Restart Routing Engine", null, (s, e) => RestartEngine());
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Exit Tray", null, (s, e) => ExitThread());

            _tray = new NotifyIcon
            {
                Icon = _blueIcon,
                Text = "SplitRouter — starting...",
                ContextMenuStrip = menu,
                Visible = true
            };
            _tray.DoubleClick += (s, e) => OpenDashboard();

            _timer = new System.Windows.Forms.Timer { Interval = 2500 };
            _timer.Tick += (s, e) => RefreshState();
            _timer.Start();
            RefreshState();
        }

        private static Icon CreateDotIcon(Color crownColor)
        {
            using (var bmp = new Bitmap(16, 16))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                using (var bg = new SolidBrush(Color.FromArgb(15, 23, 42)))
                using (var pine = new SolidBrush(Color.FromArgb(245, 158, 11)))
                using (var pen = new Pen(crownColor, 2.0f))
                {
                    g.FillEllipse(bg, 0, 0, 15, 15);
                    pen.StartCap = LineCap.Round;
                    pen.EndCap = LineCap.Round;
                    g.DrawLine(pen, 8, 7, 4, 3);
                    g.DrawLine(pen, 8, 7, 12, 3);
                    g.DrawLine(pen, 8, 6, 8, 2);
                    g.FillEllipse(pine, 5, 6, 6, 8);
                }
                IntPtr hIcon = bmp.GetHicon();
                try
                {
                    return (Icon)Icon.FromHandle(hIcon).Clone();
                }
                finally
                {
                    DestroyIcon(hIcon);
                }
            }
        }

        private Dictionary<string, object> ReadJsonFile(string fileName)
        {
            try
            {
                string path = Path.Combine(_baseDir, fileName);
                if (!File.Exists(path)) return null;
                string raw = File.ReadAllText(path, Encoding.UTF8);
                return _json.Deserialize<Dictionary<string, object>>(raw);
            }
            catch { return null; }
        }

        private void RefreshState()
        {
            var settings = ReadJsonFile("settings.json");
            var usage    = ReadJsonFile("usage.json");

            int apiPort = settings != null && settings.ContainsKey("apiPort") ? Convert.ToInt32(settings["apiPort"]) : 9090;
            string manualRoute = settings != null && settings.ContainsKey("manualRoute") ? Convert.ToString(settings["manualRoute"]) : "auto";
            bool autoSwitch = settings == null || !settings.ContainsKey("autoSwitch") || Convert.ToBoolean(settings["autoSwitch"]);

            string routeNow = "wifi-out";
            try
            {
                using (var wc = new WebClient())
                {
                    string raw = wc.DownloadString("http://127.0.0.1:" + apiPort + "/proxies/discord-route");
                    var obj = _json.Deserialize<Dictionary<string, object>>(raw);
                    if (obj != null && obj.ContainsKey("now")) routeNow = Convert.ToString(obj["now"]);
                }
            }
            catch { routeNow = "offline"; }

            double dailyMB = 0, monthlyMB = 0, rateKBs = 0;
            bool phoneConn = false, probeOk = false, capReached = false;
            if (usage != null)
            {
                if (usage.ContainsKey("dailyBytes"))      dailyMB = Convert.ToDouble(usage["dailyBytes"]) / (1024.0 * 1024.0);
                if (usage.ContainsKey("monthlyBytes"))    monthlyMB = Convert.ToDouble(usage["monthlyBytes"]) / (1024.0 * 1024.0);
                if (usage.ContainsKey("rateBytesPerSec")) rateKBs = Convert.ToDouble(usage["rateBytesPerSec"]) / 1024.0;
                if (usage.ContainsKey("phoneConnected"))  phoneConn = Convert.ToBoolean(usage["phoneConnected"]);
                if (usage.ContainsKey("probeOk"))         probeOk = Convert.ToBoolean(usage["probeOk"]);
                if (usage.ContainsKey("capReached"))      capReached = Convert.ToBoolean(usage["capReached"]);
            }

            if (routeNow != "wifi-out" && routeNow != "offline")
            {
                _tray.Icon = _greenIcon;
            }
            else if (capReached || (phoneConn && !probeOk))
            {
                _tray.Icon = _amberIcon;
            }
            else
            {
                _tray.Icon = _blueIcon;
            }

            string tip = string.Format("SplitRouter: {0} ({1:0.0} KB/s)\nToday: {2:0.0} MB", routeNow, rateKBs, dailyMB);
            _tray.Text = tip.Length > 63 ? tip.Substring(0, 63) : tip;

            _statusItem.Text = string.Format("Route: {0} | Rate: {1:0.0} KB/s{2}", routeNow, rateKBs, capReached ? " [CAP]" : "");
            _usageItem.Text  = string.Format("PhoneUSB: {0:0.0} MB today | {1:0.0} MB month", dailyMB, monthlyMB);

            _autoPlugItem.Checked = autoSwitch;
            _modeAuto.Checked     = manualRoute == "auto";
            _modePhone.Checked    = manualRoute == "phone-out";
            _modeWifi.Checked     = manualRoute == "wifi-out";
        }

        private void ToggleAutoPlug()
        {
            try
            {
                var settings = ReadJsonFile("settings.json");
                bool cur = settings == null || !settings.ContainsKey("autoSwitch") || Convert.ToBoolean(settings["autoSwitch"]);
                int uiPort = settings != null && settings.ContainsKey("uiPort") ? Convert.ToInt32(settings["uiPort"]) : 9091;
                using (var wc = new WebClient())
                {
                    wc.Headers[HttpRequestHeader.ContentType] = "application/json";
                    wc.UploadString("http://127.0.0.1:" + uiPort + "/api/route", "POST", "{\"autoSwitch\":" + (!cur ? "true" : "false") + "}");
                }
            }
            catch { }
            RefreshState();
        }

        private void SetMode(string mode)
        {
            try
            {
                var settings = ReadJsonFile("settings.json");
                if (settings != null)
                {
                    int uiPort = settings.ContainsKey("uiPort") ? Convert.ToInt32(settings["uiPort"]) : 9091;
                    using (var wc = new WebClient())
                    {
                        wc.Headers[HttpRequestHeader.ContentType] = "application/json";
                        wc.UploadString("http://127.0.0.1:" + uiPort + "/api/route", "POST", "{\"manualRoute\":\"" + mode + "\"}");
                    }
                }
            }
            catch { }
            RefreshState();
        }

        private void OpenDashboard()
        {
            var settings = ReadJsonFile("settings.json");
            int uiPort = settings != null && settings.ContainsKey("uiPort") ? Convert.ToInt32(settings["uiPort"]) : 9091;
            Process.Start("http://127.0.0.1:" + uiPort + "/");
        }

        private void RestartEngine()
        {
            try
            {
                var psi = new ProcessStartInfo("powershell.exe",
                    "-NoProfile -ExecutionPolicy Bypass -Command \"Stop-ScheduledTask -TaskName 'DiscordAutoRouter' -ErrorAction SilentlyContinue; Stop-Process -Name 'sing-box' -Force -ErrorAction SilentlyContinue; Start-ScheduledTask -TaskName 'DiscordAutoRouter'\"")
                {
                    UseShellExecute = true,
                    Verb = "runas",
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                Process.Start(psi);
            }
            catch { }
        }

        protected override void ExitThreadCore()
        {
            _timer.Stop();
            _tray.Visible = false;
            _tray.Dispose();
            base.ExitThreadCore();
        }
    }
}
