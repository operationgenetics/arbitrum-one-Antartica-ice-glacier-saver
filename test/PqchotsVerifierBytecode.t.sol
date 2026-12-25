// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/ObscuraAntarcticaDAO.sol";

/// @notice Bytecode-compatibility test against the REAL deployed PqchotsVerifier
/// (0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588, Arbitrum One) etched locally.
/// This proves the DAO integrates safely with the actual on-chain bytecode.
contract PqchotsVerifierBytecodeTest is Test {
    ObscuraAntarcticaDAO dao;

    address constant ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address constant VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address constant DAI = 0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1;
    address constant OBS = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;

    // Real runtime bytecode fetched from Arbitrum One (1844 bytes).
    bytes constant REAL_VERIFIER_BYTECODE = hex"60806040526004361015610011575f80fd5b5f3560e01c80630bef247f14610191578063524575e31461010f5780636daf2f5b146100f4578063ba9276b9146100d9578063c3ed4ce1146100795763d48fe2801461005b575f80fd5b34610075575f3660031901126100755760206040515f8152f35b5f80fd5b346100755760203660031901126100755761009560043561043e565b6040518091602082016020835281518091526020604084019201905f5b8181106100c0575050500390f35b82518452859450602093840193909201916001016100b2565b34610075575f36600319011261007557602060405160018152f35b34610075575f36600319011261007557602060405160028152f35b346100755760603660031901126100755760043567ffffffffffffffff811161007557610140903690600401610251565b6044359167ffffffffffffffff83116100755761017f6101899261017761016d6020963690600401610251565b94909236916102b8565b9236916102b8565b90602435906106b0565b604051908152f35b34610075576101003660031901126100755760243567ffffffffffffffff8111610075576101c3903690600401610251565b9060443567ffffffffffffffff8111610075576101e4903690600401610251565b9260643567ffffffffffffffff811161007557610205903690600401610251565b94909160c4359467ffffffffffffffff86116100755760209661022f610246973690600401610251565b95909460e4359760a435956084359560043561030f565b60ff60405191168152f35b9181601f840112156100755782359167ffffffffffffffff8311610075576020808501948460051b01011161007557565b90601f8019910116810190811067ffffffffffffffff8211176102a457604052565b634e487b7160e01b5f52604160045260245ffd5b9291909267ffffffffffffffff84116102a4578360051b9060208083016102e26040519182610282565b809681520191810192831161007557905b8282106102ff57505050565b81358152602091820191016102f3565b9161032888959694999c9a98926101776103459561043e565b61033336888c6102b8565b9061033f368a886102b8565b926104ae565b15610408576103719561036361036b92610177969a999a36916102b8565b9336916102b8565b916106b0565b5f92915b81518410156103f6576001908382166103c2576103928584610416565b5160405190602082019283526040820152604081526103b2606082610282565b519020925b811c93019291610375565b6103cc8584610416565b519060405190602082019283526040820152604081526103ed606082610282565b519020926103b7565b9250505003610403575f90565b600290565b505050505050505050600190565b805182101561042a5760209160051b010190565b634e487b7160e01b5f52603260045260245ffd5b90611020604051906104508183610282565b60808252601f190136602083013780925f905b6080821061047057505050565b806003600192166104818486610416565b5260021c910190610463565b9190820180921161049a57565b634e487b7160e01b5f52601160045260245ffd5b93929091926080855103610674576085835103610674576085845103610674576003825103610674575f5b6080811061064a57505f5f5b6080811061061f5750604051956110c06104ff8189610282565b60858852601f19013660208901375f5b608081106106005750505f905b600582106105d65750505f5b6085811061053b57505050505050600190565b6105458187610416565b516105508287610416565b5161055b8387610416565b519180600303926003841161049a5792905f915b808310610590575050500361058657600101610528565b5050505050505f90565b9091936001906105a96105a3878661048d565b8a610416565b511860405160208101918252886040820152604081526105ca606082610282565b5190209401919061056f565b81608001908160801161049a576001916105f460038316918a610416565b5260021c91019061051c565b8061060d60019284610416565b51610618828b610416565b520161050f565b9061062a8288610416565b51600303906003821161049a576001916106439161048d565b91016104e5565b60046106568288610416565b511015610665576001016104d9565b633dd49c9760e21b5f5260045ffd5b63ff8aef1760e01b5f5260045ffd5b80516020909101905f5b81811061069a5750505090565b825184526020938401939092019160010161068d565b916003835103610674576085815103610674576020916106ea6106f8926040519485936106e08286018099610683565b9081520190610683565b03601f198101835282610282565b5190209056fea2646970667358221220d95627475de05081b31628866cde31662f46819bde9983cb45f80502f936b7ce64736f6c634300081e0033";

    function setUp() public {
        dao = new ObscuraAntarcticaDAO();
        vm.etch(VERIFIER, REAL_VERIFIER_BYTECODE);
        // Sanity: verifier code is present
        assertGt(VERIFIER.code.length, 0);
    }

    function test_RealBytecode_Constants() public {
        (bool ok, bytes memory ret) = VERIFIER.staticcall(abi.encodeWithSelector(bytes4(0xd48fe280))); // OK()
        assertTrue(ok);
        assertEq(abi.decode(ret, (uint256)), 0);

        (ok, ret) = VERIFIER.staticcall(abi.encodeWithSelector(bytes4(0xba9276b9)));
        assertTrue(ok);
        assertEq(abi.decode(ret, (uint256)), 1);

        (ok, ret) = VERIFIER.staticcall(abi.encodeWithSelector(bytes4(0x6daf2f5b))); // ERR_MERKLE()
        assertTrue(ok);
        assertEq(abi.decode(ret, (uint256)), 2);
    }

    function test_RealBytecode_Selector524575e3_RevertsOnGarbage() public {
        // Bytecode-confirmed shape: (uint256[],uint256,uint256[]) -> status code / revert
        uint256[] memory sigArr = new uint256[](2);
        sigArr[0] = 1; sigArr[1] = 2;
        uint256[] memory pkArr = new uint256[](2);
        pkArr[0] = 3; pkArr[1] = 4;
        bytes memory callData = abi.encodeWithSelector(bytes4(0x524575e3), sigArr, uint256(keccak256("digest")), pkArr);
        (bool ok, bytes memory ret) = VERIFIER.staticcall(callData);
        // Real verifier rejects malformed/invalid input (reverts with custom error 0xff8aef17 observed on-chain).
        assertFalse(ok);
        assertGe(ret.length, 4);
        assertEq(bytes4(ret), bytes4(0xff8aef17));
    }

    function test_RealBytecode_VerifyRobotSignature_GarbageReturnsFalse_NoRevert() public {
        bytes memory pk = abi.encodePacked(bytes32(uint256(3)), bytes32(uint256(4))); // 32-byte aligned
        bytes memory sig = abi.encodePacked(bytes32(uint256(1)), bytes32(uint256(2)));
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(pk, bytes32("ROBOT_HW"), keccak256("att"));

        // Must not revert; garbage signature must not be accepted.
        bool result = dao.verifyRobotSignature(keccak256("digest"), sig);
        assertFalse(result);
    }

    function test_RealBytecode_VerifyRobotSignature_WrongLengthReturnsFalse() public {
        bytes memory pk = hex"1234"; // not 32-byte aligned
        bytes memory sig = hex"5678";
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(pk, bytes32("ROBOT_HW"), keccak256("att"));

        bool result = dao.verifyRobotSignature(keccak256("digest"), sig);
        assertFalse(result);
    }

    function test_RealBytecode_FullExecute_RejectedByRealVerifier() public {
        // Full lifecycle but robot auth must be rejected by real verifier (no valid WOTS sig).
        bytes memory pk = abi.encodePacked(bytes32(uint256(3)), bytes32(uint256(4)));
        bytes memory sig = abi.encodePacked(bytes32(uint256(1)), bytes32(uint256(2)));
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(pk, bytes32("ROBOT_HW"), keccak256("att"));

        // fund/unlock
        uint256 target = dao.BONDING_CURVE_TARGET_DAI();
        vm.mockCall(DAI, abi.encodeWithSelector(bytes4(keccak256("transferFrom(address,address,uint256)")), address(this), address(dao), target), abi.encode(true));
        dao.contributeDAI(target);
        vm.mockCall(OBS, abi.encodeWithSelector(bytes4(keccak256("transferFrom(address,address,uint256)")), address(this), address(dao), 1_000_000e18), abi.encode(true));
        dao.depositOBS(1_000_000e18);
        vm.mockCall(OBS, abi.encodeWithSelector(bytes4(keccak256("balanceOf(address)")), address(dao)), abi.encode(1_000_000e18));

        // proposal passes
        uint256 id = dao.createProposal(dao.PROJECT_WARM_OCEAN_WATER(), 100e18, address(0xB0B), "x");
        dao.vote(id, true, 50);
        // need quorum >= 50 and > against; already 50 for
        vm.warp(block.timestamp + 8 days);
        assertTrue(dao.proposalPassed(id));

        // Real verifier rejects -> DAO must revert InvalidRobotSignature (not accept, not silent success)
        vm.expectRevert(ObscuraAntarcticaDAO.InvalidRobotSignature.selector);
        vm.prank(ADMIN);
        dao.executeProposalWithRobotAuth(id, sig);
        assertFalse(dao.getProposal(id).executed);
    }
}
