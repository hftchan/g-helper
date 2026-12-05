using System.Net.NetworkInformation;

namespace GHelper.AnimeMatrix
{
    // Produces the 0-100 value that a slash meter mode draws as a bar.
    public class SlashMetricSampler
    {
        // Network uses a log scale so typical traffic stays visible:
        // 10 KB/s = empty bar, 100 MB/s = full bar.
        const double NetFloor = 10 * 1024;
        const double NetCeiling = 100 * 1024 * 1024;

        private readonly object sync = new();
        private int lastCpu;
        private long lastBytes = -1;
        private long lastTick;

        public double Read(SlashMode mode)
        {
            lock (sync)
            {
                return mode switch
                {
                    SlashMode.MetricCpu => ReadCpu(),
                    SlashMode.MetricRam => ReadRam(),
                    SlashMode.MetricNetwork => ReadNetwork(),
                    _ => 0
                };
            }
        }

        private double ReadCpu()
        {
            // Returns null on the first call (needs two samples for a delta); keep the last value then
            int? cpu = HardwareControl.GetCPUUsage();
            if (cpu is not null) lastCpu = cpu.Value;
            return lastCpu;
        }

        private static double ReadRam()
        {
            return HardwareControl.GetRAMInfo()?.percent ?? 0;
        }

        private NetworkInterface[] adapters = Array.Empty<NetworkInterface>();
        private string[] adapterIds = Array.Empty<string>();
        private long adaptersRefreshed;

        private double ReadNetwork()
        {
            long now = Environment.TickCount64;

            // Enumerating adapters is the expensive part, so cache the list and re-read it every 30 s
            if (adaptersRefreshed == 0 || now - adaptersRefreshed > 30_000)
            {
                adapters = NetworkInterface.GetAllNetworkInterfaces()
                    .Where(n => n.OperationalStatus == OperationalStatus.Up
                        // Tunnels (VPN, Tailscale) re-count traffic that also appears on the physical adapter
                        && n.NetworkInterfaceType is not (NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel))
                    .ToArray();
                adaptersRefreshed = now;
                var newIds = adapters.Select(n => n.Id).OrderBy(id => id).ToArray();
                if (!newIds.SequenceEqual(adapterIds))
                {
                    adapterIds = newIds;
                    lastBytes = -1; // adapter set changed: start a fresh baseline
                }
            }

            long bytes = 0;
            foreach (var nic in adapters)
            {
                try
                {
                    var stats = nic.GetIPStatistics();
                    bytes += stats.BytesReceived + stats.BytesSent;
                }
                catch (Exception) { }
            }

            long prevBytes = lastBytes, prevTick = lastTick;
            lastBytes = bytes;
            lastTick = now;

            // First sample, or counters went backwards (adapter removed/reset): no rate yet
            if (prevBytes < 0 || bytes < prevBytes || now <= prevTick) return 0;

            double bytesPerSec = (bytes - prevBytes) * 1000.0 / (now - prevTick);
            if (bytesPerSec <= NetFloor) return 0;
            return Math.Min(100, 100 * Math.Log(bytesPerSec / NetFloor) / Math.Log(NetCeiling / NetFloor));
        }
    }
}
