package com.local.haley.agent;
import java.util.Map;

public final class HaleyLanguagePairDecisionTest {
    static void check(String want, boolean complete, Map<String, Double> values) {
        var actual = HaleyLanguagePairDecision.choose(values,complete,"en","es",.6,.2);
        if (!java.util.Objects.equals(want, actual)) throw new AssertionError(values+" -> "+actual);
    }
    public static void main(String[] args) {
        check("en",true,Map.of("en",.75,"es",.21,"fr",.04));
        check("es",true,Map.of("en",.15,"es",.8,"fr",.05));
        check(null,true,Map.of("en",.15,"es",.1,"fr",.75));
        check(null,true,Map.of("en",.5,"es",.49,"fr",.01));
        check(null,true,Map.of("en",.61,"es",.05,"fr",.34,"de",.2));
        check(null,true,Map.of("en",.61,"es",.01,"fr",.38,"de",Double.NaN));
        check(null,true,Map.of("en",.9,"es",.1));
        check(null,false,Map.of("en",.9,"es",.09,"fr",.01));
        if (HaleyLanguagePairDecision.choose(Map.of("en",.61,"es",.01,"fr",.38),true,"en","es",.6,.25) != null) throw new AssertionError("near third language");
        check(null,true,Map.of("en",.42,"es",.16,"fr",.42));
        System.out.println("10 pair language decisions passed");
    }
}
