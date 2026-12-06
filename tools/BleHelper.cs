// BleHelper.cs - OpenHC v2 BLE 助手（NET Framework csc + Windows.winmd 编译）
using System;
using System.Collections.Generic;
using System.Text;
using System.Threading;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;

public static class BleHost
{
    const byte AD_SERVICE_DATA_16 = 0x16;
    static BluetoothLEAdvertisementPublisher pub;
    static GattServiceProvider gatt;
    static readonly List<string> seen = new List<string>();
    static BluetoothLEAdvertisementWatcher watcher;
    public static string LastError = "";

    public static string Status() { return pub == null ? "None" : pub.Status.ToString(); }

    public static string Start(byte[] payload)
    {
        try
        {
            Stop();
            pub = new BluetoothLEAdvertisementPublisher();
            var ds = new BluetoothLEAdvertisementDataSection();
            ds.DataType = AD_SERVICE_DATA_16;
            var w = new DataWriter();
            w.WriteBytes(payload);
            ds.Data = w.DetachBuffer();
            pub.Advertisement.DataSections.Add(ds);
            pub.Start();
            LastError = "";
            return "OK:" + pub.Status;
        }
        catch (Exception e)
        {
            LastError = e.GetType().Name + ":" + e.Message;
            return "ERR:" + LastError;
        }
    }

    public static string StartWithGatt(byte[] payload)
    {
        var r = Start(payload);
        if (!r.StartsWith("OK")) return r;
        try
        {
            var serviceUuid = new Guid("0000FDEE-0000-1000-8000-00805F9B34FB");
            var op = GattServiceProvider.CreateAsync(serviceUuid);
            var task = System.Threading.Tasks.Task.Run(() => op.AsTask());
            if (!task.Wait(10000)) return r + ":GattTimeout";
            gatt = op.GetResults().ServiceProvider;
            var advParams = new GattServiceProviderAdvertisingParameters();
            advParams.IsConnectable = true;
            advParams.IsDiscoverable = true;
            gatt.StartAdvertising(advParams);
            return r + ":Gatt";
        }
        catch (Exception ge)
        {
            return r + ":GattErr=" + ge.GetType().Name + ":" + ge.Message;
        }
    }

    public static string Stop()
    {
        try { if (gatt != null) { try { gatt.StopAdvertising(); } catch { } gatt = null; } } catch { }
        try { if (pub != null) { pub.Stop(); pub = null; } return "OK"; }
        catch (Exception e) { return "ERR:" + e.Message; }
    }

    static void OnAdvertisement(BluetoothLEAdvertisementWatcher sender, BluetoothLEAdvertisementReceivedEventArgs e)
    {
        try
        {
            foreach (var sec in e.Advertisement.DataSections)
            {
                if (sec.DataType != AD_SERVICE_DATA_16) continue;
                var b = new byte[sec.Data.Length];
                var dr = DataReader.FromBuffer(sec.Data);
                dr.ReadBytes(b);
                var sb = new StringBuilder();
                foreach (var x in b) sb.Append(x.ToString("X2"));
                string item = e.BluetoothAddress.ToString("X12") + ":" + sb.ToString();
                lock (seen) { if (!seen.Contains(item)) seen.Add(item); }
            }
        }
        catch { }
    }

    public static string Watch(int seconds)
    {
        seen.Clear();
        try
        {
            watcher = new BluetoothLEAdvertisementWatcher();
            watcher.ScanningMode = BluetoothLEScanningMode.Active;
            var handler = new Windows.Foundation.TypedEventHandler<BluetoothLEAdvertisementWatcher, BluetoothLEAdvertisementReceivedEventArgs>(OnAdvertisement);
            watcher.Received += handler;
            watcher.Start();
            Thread.Sleep(Math.Max(1000, seconds * 1000));
            watcher.Stop();
            try { watcher.Received -= handler; } catch { }
            lock (seen) { return string.Join(";", seen); }
        }
        catch (Exception e) { return "ERR:" + e.GetType().Name + ":" + e.Message; }
    }

    public static string LocalAddress()
    {
        try
        {
            var op = BluetoothAdapter.GetDefaultAsync();
            var task = System.Threading.Tasks.Task.Run(() => op.AsTask());
            if (!task.Wait(3000)) return "timeout";
            var a = op.GetResults();
            if (a == null) return "none";
            return a.BluetoothAddress.ToString("X12");
        }
        catch (Exception e) { return "ERR:" + e.GetType().Name; }
    }
}
