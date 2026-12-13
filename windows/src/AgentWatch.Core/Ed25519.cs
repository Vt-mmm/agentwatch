// Ed25519 signature verification (RFC 8032, section 5.1.7), verify only.
// .NET 8 and .NET Framework have no Ed25519, and install.ps1 must check the
// release signature before the app exists, so install.ps1 compiles this exact
// file with Add-Type (tests compare the two copies). Keep it to C# 5 syntax:
// Windows PowerShell 5.1 compiles with the .NET Framework C# 5 compiler.
// Not constant time: it only handles public data (key, message, signature).
using System;
using System.Numerics;
using System.Security.Cryptography;

namespace AgentWatch
{
    public static class Ed25519
    {
        static readonly BigInteger P = BigInteger.Pow(2, 255) - 19;
        static readonly BigInteger L = BigInteger.Pow(2, 252) + BigInteger.Parse("27742317777372353535851937790883648493");
        static readonly BigInteger D = Mod(-121665 * Inverse(121666));
        static readonly BigInteger SqrtM1 = BigInteger.ModPow(2, (P - 1) / 4, P);
        static readonly BigInteger[] B = BasePoint();

        public static bool Verify(byte[] publicKey, byte[] message, byte[] signature)
        {
            if (publicKey == null || message == null || signature == null) return false;
            if (publicKey.Length != 32 || signature.Length != 64) return false;
            BigInteger[] a = Decompress(publicKey, 0);
            if (a.Length == 0) return false;
            BigInteger[] r = Decompress(signature, 0);
            if (r.Length == 0) return false;
            BigInteger s = FromLittleEndian(signature, 32, 32);
            if (s >= L) return false;
            byte[] input = new byte[64 + message.Length];
            Buffer.BlockCopy(signature, 0, input, 0, 32);
            Buffer.BlockCopy(publicKey, 0, input, 32, 32);
            Buffer.BlockCopy(message, 0, input, 64, message.Length);
            byte[] digest;
            using (SHA512 sha = SHA512.Create()) { digest = sha.ComputeHash(input); }
            BigInteger h = FromLittleEndian(digest, 0, 64) % L;
            return Equal(Multiply(s, B), Add(r, Multiply(h, a)));
        }

        static BigInteger Mod(BigInteger value)
        {
            BigInteger result = value % P;
            return result.Sign < 0 ? result + P : result;
        }

        static BigInteger Inverse(BigInteger value) { return BigInteger.ModPow(Mod(value), P - 2, P); }

        static BigInteger FromLittleEndian(byte[] bytes, int offset, int count)
        {
            byte[] copy = new byte[count + 1]; // trailing zero keeps it unsigned
            Buffer.BlockCopy(bytes, offset, copy, 0, count);
            return new BigInteger(copy);
        }

        static BigInteger[] BasePoint()
        {
            BigInteger y = Mod(4 * Inverse(5));
            BigInteger x = RecoverX(y, 0);
            return new BigInteger[] { x, y, BigInteger.One, Mod(x * y) };
        }

        // Points in extended coordinates (X, Y, Z, T), x = X/Z, y = Y/Z, xy = T/Z.
        static BigInteger[] Add(BigInteger[] p, BigInteger[] q)
        {
            BigInteger a = Mod((p[1] - p[0]) * (q[1] - q[0]));
            BigInteger b = Mod((p[1] + p[0]) * (q[1] + q[0]));
            BigInteger c = Mod(2 * p[3] * q[3] * D);
            BigInteger d = Mod(2 * p[2] * q[2]);
            BigInteger e = b - a, f = d - c, g = d + c, h = b + a;
            return new BigInteger[] { Mod(e * f), Mod(g * h), Mod(f * g), Mod(e * h) };
        }

        static BigInteger[] Multiply(BigInteger scalar, BigInteger[] point)
        {
            BigInteger[] result = new BigInteger[] { BigInteger.Zero, BigInteger.One, BigInteger.One, BigInteger.Zero };
            BigInteger[] addend = point;
            while (scalar.Sign > 0)
            {
                if (!scalar.IsEven) result = Add(result, addend);
                addend = Add(addend, addend);
                scalar = scalar >> 1;
            }
            return result;
        }

        static bool Equal(BigInteger[] p, BigInteger[] q)
        {
            return Mod(p[0] * q[2] - q[0] * p[2]).IsZero && Mod(p[1] * q[2] - q[1] * p[2]).IsZero;
        }

        static BigInteger RecoverX(BigInteger y, int sign)
        {
            if (y >= P) return BigInteger.MinusOne;
            BigInteger x2 = Mod((y * y - 1) * Inverse(D * y * y + 1));
            if (x2.IsZero) return sign == 0 ? BigInteger.Zero : BigInteger.MinusOne;
            BigInteger x = BigInteger.ModPow(x2, (P + 3) / 8, P);
            if (!Mod(x * x - x2).IsZero) x = Mod(x * SqrtM1);
            if (!Mod(x * x - x2).IsZero) return BigInteger.MinusOne;
            if ((x.IsEven ? 0 : 1) != sign) x = P - x;
            return x;
        }

        static BigInteger[] Decompress(byte[] bytes, int offset)
        {
            byte[] copy = new byte[32];
            Buffer.BlockCopy(bytes, offset, copy, 0, 32);
            int sign = copy[31] >> 7;
            copy[31] &= 0x7f;
            BigInteger y = FromLittleEndian(copy, 0, 32);
            BigInteger x = RecoverX(y, sign);
            if (x.Sign < 0) return new BigInteger[0]; // not a point (no nulls: nullable-clean for net8)
            return new BigInteger[] { x, y, BigInteger.One, Mod(x * y) };
        }
    }
}
